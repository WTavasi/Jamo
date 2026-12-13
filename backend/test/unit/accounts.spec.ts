import { generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { type INestApplication, type ExecutionContext } from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import { Test } from '@nestjs/testing';
import type { Request } from 'express';
import request from 'supertest';
import { AccountsController as GatewayAccounts } from '../../src/apps/gateway/accounts.controller';
import { DeviceSignatureGuard } from '../../src/apps/gateway/device-signature.guard';
import type { EdgeStore } from '../../src/apps/gateway/edge-store';
import { AccountsController } from '../../src/apps/portfolio/accounts.controller';
import { AccountsService } from '../../src/apps/portfolio/accounts.service';
import { configureApp } from '../../src/common/bootstrap';
import * as contract from '../../src/common/contracts/accounts';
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

// DESIGN.md §6.2, §8.2, §16; docs/security/threat-models/phase-2-manual-accounts.md. Manual
// accounts against an in-memory database: ownership in every query (IDOR), encryption at rest,
// validation, limits, fail-closed errors, the internal API's caller rules and the gateway's
// session handling. The real stack runs in infra/scripts/auth-flow.mjs.

const ALICE = '0b9e1c2a-4f5d-4e6a-8b7c-1d2e3f4a5b6c';
const BOB = '7c1d2e3f-4a5b-4c6d-8e7f-9a0b1c2d3e4f';

let keys: MemoryKeyProvider;
let rows: Record<string, unknown>[];
let accounts: ReturnType<typeof table>;
let service: AccountsService;

/** The stored row at `index`; fails the test if it is missing. */
function at(index: number): Record<string, unknown> {
  const row = rows[index];
  if (!row) throw new Error(`no row ${index}`);
  return row;
}

const input = (overrides: Partial<Record<string, unknown>> = {}): contract.CreateAccount =>
  contract.createAccount.parse({ kind: 'mobile_money', name: 'M-Pesa', currency: 'KES', balanceMinor: '1250050', ...overrides });

beforeEach(() => {
  keys = new MemoryKeyProvider();
  configureCrypto(keys, loadSuiteConfig());
  rows = [];
  accounts = table(rows);
  service = new AccountsService({ account: accounts } as unknown as PrismaClient);
});
afterEach(() => {
  resetCryptoForTests();
});

describe('AccountsService', () => {
  it('stores name and balance encrypted, and gives them back to the owner', async () => {
    const created = await service.create(ALICE, input());
    expect(created).toMatchObject({ kind: 'mobile_money', name: 'M-Pesa', currency: 'KES', balanceMinor: '1250050' });

    const stored = JSON.stringify(rows[0]);
    expect(stored).not.toContain('M-Pesa');
    expect(stored).not.toContain('1250050');
    expect(rows[0]).toMatchObject({ userId: ALICE, currency: 'KES', kind: 'mobile_money' });

    await expect(service.list(ALICE)).resolves.toEqual([created]);
  });

  it('keeps 18-digit and negative balances exact', async () => {
    await service.create(ALICE, input({ balanceMinor: '-999999999999999999' }));
    await service.create(ALICE, input({ balanceMinor: '000123' }));
    const listed = await service.list(ALICE);
    expect(listed.map((a) => a.balanceMinor)).toEqual(['-999999999999999999', '123']);
  });

  it("lists only the caller's own accounts", async () => {
    await service.create(ALICE, input({ name: 'Alice KCB', kind: 'bank' }));
    await service.create(BOB, input({ name: 'Bob M-Pesa' }));
    expect((await service.list(ALICE)).map((a) => a.name)).toEqual(['Alice KCB']);
    expect((await service.list(BOB)).map((a) => a.name)).toEqual(['Bob M-Pesa']);
  });

  it("cannot update or remove another user's account (IDOR), and changes nothing", async () => {
    const bobs = await service.create(BOB, input({ name: 'Bob M-Pesa' }));
    const before = JSON.stringify(rows);

    await expect(service.update(ALICE, { id: bobs.id, name: 'Mine now' })).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.remove(ALICE, bobs.id)).rejects.toMatchObject({ code: 'not_found' });
    expect(JSON.stringify(rows)).toBe(before);
    await expect(service.list(BOB)).resolves.toHaveLength(1);
  });

  it('updates the name, kind or balance; a new balance moves the balance time', async () => {
    const created = await service.create(ALICE, input());
    at(0).balanceAt = new Date('2026-01-01T00:00:00Z');

    const renamed = await service.update(ALICE, { id: created.id, name: 'Safaricom M-Pesa', kind: 'other' });
    expect(renamed).toMatchObject({ name: 'Safaricom M-Pesa', kind: 'other', balanceMinor: '1250050', balanceAt: '2026-01-01T00:00:00.000Z' });

    const rebalanced = await service.update(ALICE, { id: created.id, balanceMinor: '0099' });
    expect(rebalanced.balanceMinor).toBe('99');
    expect(Date.parse(rebalanced.balanceAt)).toBeGreaterThan(Date.parse('2026-01-02'));
  });

  it('removes the account at once (no soft delete)', async () => {
    const created = await service.create(ALICE, input());
    await service.remove(ALICE, created.id);
    expect(rows).toHaveLength(0);
    await expect(service.remove(ALICE, created.id)).rejects.toMatchObject({ code: 'not_found' });
  });

  it(`refuses more than ${contract.MAX_ACCOUNTS} accounts per user`, async () => {
    for (let i = 0; i < contract.MAX_ACCOUNTS; i += 1) rows.push({ id: `a${i}`, userId: ALICE, createdAt: new Date() });
    await expect(service.create(ALICE, input())).rejects.toMatchObject({ code: 'forbidden', detail: 'account_limit' });
    await expect(service.create(BOB, input())).resolves.toBeDefined();
  });

  it("fails closed when a stored field was swapped with another user's or another column's ciphertext", async () => {
    await service.create(ALICE, input());
    await service.create(BOB, input({ name: 'Bob M-Pesa' }));
    const alice = at(0);
    const bob = at(1);

    const aliceName = alice.name;
    alice.name = bob.name;
    await expect(service.list(ALICE)).rejects.toMatchObject({ reason: 'decryption_failed' });

    alice.name = aliceName;
    alice.balanceMinor = alice.name;
    await expect(service.list(ALICE)).rejects.toMatchObject({ reason: 'decryption_failed' });
  });

  it('fails closed when a stored field is not an envelope at all', async () => {
    await service.create(ALICE, input());
    at(0).name = 'M-Pesa';
    await expect(service.list(ALICE)).rejects.toMatchObject({ reason: 'invalid_envelope' });
  });

  it('fails closed when the key or the database is unavailable', async () => {
    await service.create(ALICE, input());
    keys.failing = true;
    await expect(service.list(ALICE)).rejects.toMatchObject({ reason: 'key_unavailable' });
    await expect(service.create(ALICE, input())).rejects.toMatchObject({ reason: 'key_unavailable' });

    keys.failing = false;
    const broken = new AccountsService({
      account: { findMany: () => Promise.reject(new Error('connection lost')) },
    } as unknown as PrismaClient);
    await expect(broken.list(ALICE)).rejects.toThrow('connection lost');
  });
});

describe('account request validation (gateway and portfolio)', () => {
  it.each<[string, unknown]>([
    ['an unknown currency', { kind: 'bank', name: 'KCB', currency: 'ABC', balanceMinor: '1' }],
    ['a lower-case currency', { kind: 'bank', name: 'KCB', currency: 'kes', balanceMinor: '1' }],
    ['an unknown kind', { kind: 'crypto', name: 'KCB', currency: 'KES', balanceMinor: '1' }],
    ['an empty name', { kind: 'bank', name: '   ', currency: 'KES', balanceMinor: '1' }],
    ['a name over 60 characters', { kind: 'bank', name: 'x'.repeat(61), currency: 'KES', balanceMinor: '1' }],
    ['a name with control characters', { kind: 'bank', name: 'KCB\u0000', currency: 'KES', balanceMinor: '1' }],
    ['a name with markup', { kind: 'bank', name: '<script>', currency: 'KES', balanceMinor: '1' }],
    ['a decimal balance', { kind: 'bank', name: 'KCB', currency: 'KES', balanceMinor: '12.50' }],
    ['a balance as a JSON number', { kind: 'bank', name: 'KCB', currency: 'KES', balanceMinor: 1250 }],
    ['a balance in exponent form', { kind: 'bank', name: 'KCB', currency: 'KES', balanceMinor: '1e3' }],
    ['a 19-digit balance', { kind: 'bank', name: 'KCB', currency: 'KES', balanceMinor: '1'.repeat(19) }],
    ['a user id in the body', { kind: 'bank', name: 'KCB', currency: 'KES', balanceMinor: '1', userId: BOB }],
  ])('refuses %s', (_name, body) => {
    expect(contract.createAccount.safeParse(body).success).toBe(false);
  });

  it('accepts everyday account names', () => {
    for (const name of ["Mama's Chama", 'KCB 1234', 'Stanbic (USD)', 'Mwalimu Sacco', 'Équité & Co.']) {
      expect(contract.createAccount.safeParse({ kind: 'bank', name, currency: 'USD', balanceMinor: '0' }).success).toBe(true);
    }
  });

  it('refuses an update that changes nothing, a currency change, or a malformed id', () => {
    const id = '11111111-1111-4111-8111-111111111111';
    expect(contract.updateAccount.safeParse({ id }).success).toBe(false);
    expect(contract.updateAccount.safeParse({ id, currency: 'USD' }).success).toBe(false);
    expect(contract.removeAccount.safeParse({ id: "1' OR '1'='1" }).success).toBe(false);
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
  configureServiceIdentity({
    self: 'portfolio',
    privateKeyPem: portfolioKey.priv,
    trustedCallers: { gateway: gatewayKey.pub, identity: identityKey.pub },
  });
}

describe("portfolio's internal account API", () => {
  let app: INestApplication;

  beforeEach(async () => {
    const moduleRef = await Test.createTestingModule({
      controllers: [AccountsController],
      providers: [{ provide: AccountsService, useValue: service }],
    }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    configureApp(app, new JsonLogger('portfolio'));
    await app.init();
  });
  afterEach(async () => {
    await app.close();
  });

  it('serves the gateway, for the user named in its token only', async () => {
    await service.create(ALICE, input({ name: 'Alice KCB' }));
    await service.create(BOB, input({ name: 'Bob M-Pesa' }));
    const token = tokenFrom('gateway', 'accounts.list', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer()).get('/internal/accounts').set('x-service-token', token);
    expect(res.status).toBe(200);
    expect((res.body as contract.AccountList).accounts.map((a) => a.name)).toEqual(['Alice KCB']);
  });

  it.each<[string, () => Record<string, string>]>([
    ['no token', () => ({})],
    ['a token from identity (not an allowed caller)', () => ({ 'x-service-token': tokenFrom('identity', 'accounts.list', ALICE) })],
    ['a gateway token for another operation', () => ({ 'x-service-token': tokenFrom('gateway', 'accounts.remove', ALICE) })],
    ['a gateway token that names no user', () => ({ 'x-service-token': tokenFrom('gateway', 'accounts.list') })],
    ['a forged token', () => ({ 'x-service-token': 'st1.e30.AAAA' })],
  ])('refuses %s with the safe error shape', async (_name, headers) => {
    await service.create(ALICE, input());
    const h = headers();
    asPortfolio();
    const res = await request(app.getHttpServer()).get('/internal/accounts').set(h);
    expect(res.status).toBe(401);
    expect(JSON.stringify(res.body)).not.toContain('M-Pesa');
    expect(res.body).toEqual({ error: { code: 'unauthenticated', message: expect.any(String) as string, requestId: expect.any(String) as string } });
  });

  it("answers not_found for another user's account and leaves it alone", async () => {
    const bobs = await service.create(BOB, input());
    const token = tokenFrom('gateway', 'accounts.remove', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer()).post('/internal/accounts/remove').set('x-service-token', token).send({ id: bobs.id });
    expect(res.status).toBe(404);
    expect(rows).toHaveLength(1);
  });

  it('validates the body again, even from the gateway', async () => {
    const token = tokenFrom('gateway', 'accounts.create', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer())
      .post('/internal/accounts')
      .set('x-service-token', token)
      .send({ kind: 'bank', name: 'KCB', currency: 'KES', balanceMinor: '1', userId: BOB });
    expect(res.status).toBe(400);
    expect(rows).toHaveLength(0);
  });

  it('hides a storage failure behind the generic error', async () => {
    await service.create(ALICE, input());
    at(0).name = 'tampered';
    const token = tokenFrom('gateway', 'accounts.list', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer()).get('/internal/accounts').set('x-service-token', token);
    expect(res.status).toBe(500);
    expect(res.body).toEqual({ error: { code: 'internal_error', message: expect.any(String) as string, requestId: expect.any(String) as string } });
  });
});

// ---------------------------------------------------------------- the gateway's account routes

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

describe("the gateway's account routes", () => {
  let portfolioCalls: unknown[][];
  let guard: DeviceSignatureGuard;
  let controller: GatewayAccounts;

  beforeEach(() => {
    portfolioCalls = [];
    const edge = { claimNonce: () => Promise.resolve(true), withinLimit: () => Promise.resolve(true) } as unknown as EdgeStore;
    const identity = {
      call: () => Promise.resolve({ userId: ALICE, deviceId: 'd1', devicePublicKey: DEVICE_KEY }),
    } as unknown as InternalClient;
    const portfolio = {
      call: (...args: unknown[]) => {
        portfolioCalls.push(args);
        return Promise.resolve({});
      },
    } as unknown as InternalClient;
    guard = new DeviceSignatureGuard(new Reflector(), edge, identity);
    controller = new GatewayAccounts(portfolio);
  });

  it('sends portfolio the user from the session, never from the request', async () => {
    const body = { kind: 'bank', name: 'KCB', currency: 'KES', balanceMinor: '100' };
    const req = signedRequest('POST', '/v1/accounts', JSON.stringify(body));
    await guard.canActivate(sessionContext(req));
    await controller.create(req, body);
    expect(portfolioCalls).toEqual([['POST', '/internal/accounts', 'accounts.create', { userId: ALICE, body }]]);
  });

  it('refuses a body that names a user, before calling portfolio', async () => {
    const body = { kind: 'bank', name: 'KCB', currency: 'KES', balanceMinor: '100', userId: BOB };
    const req = signedRequest('POST', '/v1/accounts', JSON.stringify(body));
    await guard.canActivate(sessionContext(req));
    await expect(controller.create(req, body)).rejects.toMatchObject({ code: 'validation_failed' });
    expect(portfolioCalls).toHaveLength(0);
  });

  it('refuses a request the guard did not verify', async () => {
    const req = signedRequest('GET', '/v1/accounts', '');
    await expect(controller.list(req)).rejects.toMatchObject({ code: 'unauthenticated' });
    expect(portfolioCalls).toHaveLength(0);
  });

  it('marks every account route no-store', () => {
    for (const name of ['list', 'create', 'update', 'remove'] as const) {
      const headers = Reflect.getMetadata('__headers__', Reflect.get(GatewayAccounts.prototype, name) as object) as { name: string; value: string }[];
      expect(headers).toContainEqual({ name: 'Cache-Control', value: 'no-store' });
    }
  });
});
