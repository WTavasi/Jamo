import { generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { type ExecutionContext, type INestApplication } from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import { Test } from '@nestjs/testing';
import type { Request } from 'express';
import request from 'supertest';
import { DeviceSignatureGuard } from '../../src/apps/gateway/device-signature.guard';
import type { EdgeStore } from '../../src/apps/gateway/edge-store';
import { GoalsController as GatewayGoals } from '../../src/apps/gateway/goals.controller';
import { AccountsService } from '../../src/apps/portfolio/accounts.service';
import { GoalsController } from '../../src/apps/portfolio/goals.controller';
import { GoalsService } from '../../src/apps/portfolio/goals.service';
import { configureApp } from '../../src/common/bootstrap';
import * as accountContract from '../../src/common/contracts/accounts';
import * as contract from '../../src/common/contracts/goals';
import type { PrismaClient } from '../../src/common/db/prisma';
import type { InternalClient } from '../../src/common/internal-http/internal-client';
import { JsonLogger } from '../../src/common/logging/json-logger';
import {
  configureCrypto,
  configureServiceIdentity,
  issueServiceToken,
  loadSuiteConfig,
  requestSigningInput,
  resetCryptoForTests,
} from '../../src/security/crypto';
import { DEVICE_SIGNED_KEY } from '../../src/security/policy/device-signed.decorator';
import { table } from '../support/fake-identity';
import { MemoryKeyProvider } from '../support/memory-key-provider';

// docs/security/threat-models/phase-2-goals.md; DESIGN.md §16. Goals against an in-memory
// database: encryption at rest, links only to the caller's own account in the same currency,
// ownership in every query (IDOR), validation, limits, fail-closed errors, the internal API's
// caller rules and the gateway's session handling. The database's own foreign key on
// (account, owner) is exercised against Postgres in infra/scripts/auth-flow.mjs.

const ALICE = '0b9e1c2a-4f5d-4e6a-8b7c-1d2e3f4a5b6c';
const BOB = '7c1d2e3f-4a5b-4c6d-8e7f-9a0b1c2d3e4f';

type Row = Record<string, unknown>;
let keys: MemoryKeyProvider;
let accountRows: Row[];
let goalRows: Row[];
let accounts: AccountsService;
let service: GoalsService;

async function newAccount(owner: string, currency = 'KES'): Promise<string> {
  const created = await accounts.create(owner, accountContract.createAccount.parse({ kind: 'bank', name: 'Savings', currency, balanceMinor: '5000' }));
  return created.id;
}

const goal = (overrides: Row = {}): contract.CreateGoal =>
  contract.createGoal.parse({ name: 'School fees', targetMinor: '15000000', currency: 'KES', dueDate: '2027-01-05', ...overrides });

beforeEach(() => {
  keys = new MemoryKeyProvider();
  configureCrypto(keys, loadSuiteConfig());
  accountRows = [];
  goalRows = [];
  const db = { account: table(accountRows), goal: table(goalRows) } as unknown as PrismaClient;
  accounts = new AccountsService(db);
  service = new GoalsService(db);
});
afterEach(() => {
  resetCryptoForTests();
});

describe('GoalsService', () => {
  it('stores name, target and saved amount encrypted, and gives them back to the owner', async () => {
    const created = await service.create(ALICE, goal({ savedMinor: '000250000' }));
    expect(created).toMatchObject({ name: 'School fees', targetMinor: '15000000', savedMinor: '250000', currency: 'KES', linkedAccountId: null, dueDate: '2027-01-05' });
    const stored = JSON.stringify(goalRows);
    for (const secret of ['School', '15000000', '250000']) expect(stored).not.toContain(secret);
    await expect(service.list(ALICE)).resolves.toEqual([created]);
  });

  it("links only to the caller's own account, in the goal's currency", async () => {
    const mine = await newAccount(ALICE);
    const dollars = await newAccount(ALICE, 'USD');
    const theirs = await newAccount(BOB);

    await expect(service.create(ALICE, goal({ linkedAccountId: mine }))).resolves.toMatchObject({ linkedAccountId: mine });
    await expect(service.create(ALICE, goal({ linkedAccountId: theirs }))).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.create(ALICE, goal({ linkedAccountId: dollars }))).rejects.toMatchObject({ code: 'validation_failed', detail: 'currency_mismatch' });
    expect(goalRows).toHaveLength(1);
  });

  it('changes name, target, saved amount, link and due date; null clears', async () => {
    const mine = await newAccount(ALICE);
    const created = await service.create(ALICE, goal());
    const linked = await service.update(ALICE, { id: created.id, linkedAccountId: mine, targetMinor: '200', name: 'Fees' });
    expect(linked).toMatchObject({ linkedAccountId: mine, targetMinor: '200', name: 'Fees', dueDate: '2027-01-05' });
    const cleared = await service.update(ALICE, { id: created.id, linkedAccountId: null, dueDate: null, savedMinor: '50' });
    expect(cleared).toMatchObject({ linkedAccountId: null, dueDate: null, savedMinor: '50' });
  });

  it("cannot read, change, re-link or remove another user's goal (IDOR), and changes nothing", async () => {
    const bobs = await service.create(BOB, goal());
    const mine = await newAccount(ALICE);
    const before = JSON.stringify(goalRows);
    await expect(service.update(ALICE, { id: bobs.id, name: 'Mine now' })).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.update(ALICE, { id: bobs.id, linkedAccountId: mine })).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.remove(ALICE, bobs.id)).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.list(ALICE)).resolves.toEqual([]);
    expect(JSON.stringify(goalRows)).toBe(before);
  });

  it("refuses to re-link one's own goal to someone else's account", async () => {
    const created = await service.create(ALICE, goal());
    const theirs = await newAccount(BOB);
    await expect(service.update(ALICE, { id: created.id, linkedAccountId: theirs })).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.list(ALICE)).resolves.toMatchObject([{ linkedAccountId: null }]);
  });

  it('removes a goal at once', async () => {
    const created = await service.create(ALICE, goal());
    await service.remove(ALICE, created.id);
    expect(goalRows).toHaveLength(0);
  });

  it(`refuses more than ${contract.MAX_GOALS} goals per user`, async () => {
    for (let i = 0; i < contract.MAX_GOALS; i += 1) goalRows.push({ id: `g${i}`, userId: ALICE, createdAt: new Date() });
    await expect(service.create(ALICE, goal())).rejects.toMatchObject({ code: 'forbidden', detail: 'goal_limit' });
  });

  it('fails closed on swapped ciphertext or an unavailable key', async () => {
    await service.create(ALICE, goal());
    const [row] = goalRows as [Row];
    const target = row.targetMinor;
    row.targetMinor = row.savedMinor;
    await expect(service.list(ALICE)).rejects.toMatchObject({ reason: 'decryption_failed' });
    row.targetMinor = target;
    keys.failing = true;
    await expect(service.list(ALICE)).rejects.toMatchObject({ reason: 'key_unavailable' });
  });
});

describe('goal request validation (gateway and portfolio)', () => {
  const ok = { name: 'Holiday', targetMinor: '100', currency: 'KES' };

  it('accepts an ordinary goal', () => {
    expect(contract.createGoal.safeParse(ok).success).toBe(true);
    expect(contract.createGoal.safeParse({ ...ok, savedMinor: '0', dueDate: '2028-02-29' }).success).toBe(true);
  });

  it.each<[string, Row]>([
    ['a zero target', { targetMinor: '0' }],
    ['a negative target', { targetMinor: '-100' }],
    ['a target as a JSON number', { targetMinor: 100 }],
    ['a negative saved amount', { savedMinor: '-1' }],
    ['a 19-digit target', { targetMinor: '1'.repeat(19) }],
    ['an unknown currency', { currency: 'ABC' }],
    ['a name with markup', { name: '<b>x</b>' }],
    ['an impossible date', { dueDate: '2027-02-30' }],
    ['a date with a time', { dueDate: '2027-01-05T00:00:00Z' }],
    ['a date past 2100', { dueDate: '2101-01-01' }],
    ['a malformed account id', { linkedAccountId: "1' OR '1'='1" }],
    ['a user id', { userId: BOB }],
  ])('refuses %s', (_name, change) => {
    expect(contract.createGoal.safeParse({ ...ok, ...change }).success).toBe(false);
  });

  it('refuses an update that changes nothing or changes the currency', () => {
    const id = '11111111-1111-4111-8111-111111111111';
    expect(contract.updateGoal.safeParse({ id }).success).toBe(false);
    expect(contract.updateGoal.safeParse({ id, currency: 'USD' }).success).toBe(false);
    expect(contract.updateGoal.safeParse({ id, linkedAccountId: null }).success).toBe(true);
  });
});

// ---------------------------------------------------------------- portfolio's internal API

const edKeys = () => {
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  return { priv: privateKey.export({ format: 'pem', type: 'pkcs8' }), pub: publicKey.export({ format: 'pem', type: 'spki' }) };
};
const gatewayKey = edKeys();
const identityKey = edKeys();
const portfolioKey = edKeys();

function tokenFrom(self: 'gateway' | 'identity', op: string, userId?: string): string {
  configureServiceIdentity({ self, privateKeyPem: (self === 'gateway' ? gatewayKey : identityKey).priv, trustedCallers: {} });
  return issueServiceToken('portfolio', op, userId);
}

function asPortfolio(): void {
  configureServiceIdentity({ self: 'portfolio', privateKeyPem: portfolioKey.priv, trustedCallers: { gateway: gatewayKey.pub, identity: identityKey.pub } });
}

describe("portfolio's internal goal API", () => {
  let app: INestApplication;

  beforeEach(async () => {
    const moduleRef = await Test.createTestingModule({ controllers: [GoalsController], providers: [{ provide: GoalsService, useValue: service }] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    configureApp(app, new JsonLogger('portfolio'));
    await app.init();
  });
  afterEach(async () => {
    await app.close();
  });

  it('serves the gateway, for the user named in its token only', async () => {
    await service.create(ALICE, goal());
    await service.create(BOB, goal({ name: 'Bob car' }));
    const token = tokenFrom('gateway', 'goals.list', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer()).get('/internal/goals').set('x-service-token', token);
    expect(res.status).toBe(200);
    expect((res.body as contract.GoalList).goals.map((g) => g.name)).toEqual(['School fees']);
  });

  it.each<[string, () => Record<string, string>]>([
    ['no token', () => ({})],
    ['a token from identity', () => ({ 'x-service-token': tokenFrom('identity', 'goals.list', ALICE) })],
    ['a gateway token for another operation', () => ({ 'x-service-token': tokenFrom('gateway', 'goals.remove', ALICE) })],
    ['a gateway token that names no user', () => ({ 'x-service-token': tokenFrom('gateway', 'goals.list') })],
  ])('refuses %s', async (_name, headers) => {
    await service.create(ALICE, goal());
    const h = headers();
    asPortfolio();
    const res = await request(app.getHttpServer()).get('/internal/goals').set(h);
    expect(res.status).toBe(401);
    expect(JSON.stringify(res.body)).not.toContain('School');
  });

  it("answers not_found for another user's goal and leaves it alone", async () => {
    const bobs = await service.create(BOB, goal());
    const token = tokenFrom('gateway', 'goals.remove', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer()).post('/internal/goals/remove').set('x-service-token', token).send({ id: bobs.id });
    expect(res.status).toBe(404);
    expect(goalRows).toHaveLength(1);
  });
});

// ---------------------------------------------------------------- the gateway's goal routes

const device = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const DEVICE_KEY = device.publicKey.export({ format: 'der', type: 'spki' }).toString('base64url');
const SESSION = randomBytes(32).toString('base64url');

function signedRequest(method: string, path: string, body: string): Request {
  const timestamp = String(Math.floor(Date.now() / 1000));
  const nonce = randomBytes(16).toString('base64url');
  const raw = Buffer.from(body);
  const signature = sign('sha256', requestSigningInput({ method, path, timestamp, nonce, body: raw }), device.privateKey).toString('base64url');
  return {
    method,
    path,
    originalUrl: path,
    headers: { 'x-jamo-timestamp': timestamp, 'x-jamo-nonce': nonce, 'x-jamo-signature': signature, authorization: `Bearer ${SESSION}` },
    rawBody: raw,
    socket: { remoteAddress: '203.0.113.9' },
  } as unknown as Request;
}

function sessionContext(req: Request): ExecutionContext {
  const handler = () => undefined;
  Reflect.defineMetadata(DEVICE_SIGNED_KEY, 'session', handler);
  return { getHandler: () => handler, getClass: () => Object, switchToHttp: () => ({ getRequest: () => req }) } as unknown as ExecutionContext;
}

describe("the gateway's goal routes", () => {
  let portfolioCalls: unknown[][];
  let guard: DeviceSignatureGuard;
  let controller: GatewayGoals;

  beforeEach(() => {
    portfolioCalls = [];
    const edge = { claimNonce: () => Promise.resolve(true), withinLimit: () => Promise.resolve(true) } as unknown as EdgeStore;
    const identity = { call: () => Promise.resolve({ userId: ALICE, deviceId: 'd1', devicePublicKey: DEVICE_KEY }) } as unknown as InternalClient;
    const portfolio = {
      call: (...args: unknown[]) => {
        portfolioCalls.push(args);
        return Promise.resolve({});
      },
    } as unknown as InternalClient;
    guard = new DeviceSignatureGuard(new Reflector(), edge, identity);
    controller = new GatewayGoals(portfolio);
  });

  it('sends portfolio the user from the session, and refuses a body naming one', async () => {
    const body = { name: 'Holiday', targetMinor: '100', currency: 'KES' };
    const req = signedRequest('POST', '/v1/goals', JSON.stringify(body));
    await guard.canActivate(sessionContext(req));
    await controller.create(req, body);
    expect(portfolioCalls).toEqual([['POST', '/internal/goals', 'goals.create', { userId: ALICE, body }]]);
    await expect(controller.create(req, { ...body, userId: BOB })).rejects.toMatchObject({ code: 'validation_failed' });
    expect(portfolioCalls).toHaveLength(1);
  });

  it('refuses a request the guard did not verify', async () => {
    await expect(controller.list(signedRequest('GET', '/v1/goals', ''))).rejects.toMatchObject({ code: 'unauthenticated' });
    expect(portfolioCalls).toHaveLength(0);
  });

  it('marks every goal route no-store', () => {
    for (const name of ['list', 'create', 'update', 'remove'] as const) {
      const headers = Reflect.getMetadata('__headers__', Reflect.get(GatewayGoals.prototype, name) as object) as { name: string; value: string }[];
      expect(headers).toContainEqual({ name: 'Cache-Control', value: 'no-store' });
    }
  });
});
