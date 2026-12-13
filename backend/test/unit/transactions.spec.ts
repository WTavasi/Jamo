import { generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { type ExecutionContext, type INestApplication } from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import { Test } from '@nestjs/testing';
import type { Request } from 'express';
import request from 'supertest';
import { DeviceSignatureGuard } from '../../src/apps/gateway/device-signature.guard';
import type { EdgeStore } from '../../src/apps/gateway/edge-store';
import { TransactionsController as GatewayTransactions } from '../../src/apps/gateway/transactions.controller';
import { AccountsService } from '../../src/apps/portfolio/accounts.service';
import { TransactionsController } from '../../src/apps/portfolio/transactions.controller';
import { TransactionsService } from '../../src/apps/portfolio/transactions.service';
import { configureApp } from '../../src/common/bootstrap';
import * as accountContract from '../../src/common/contracts/accounts';
import * as contract from '../../src/common/contracts/transactions';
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
import { settle, table } from '../support/fake-identity';
import { MemoryKeyProvider } from '../support/memory-key-provider';

// docs/security/threat-models/phase-2-transactions.md; DESIGN.md §16. Manual transactions
// against an in-memory database: the balance moves with each change and rolls back with a
// failure, ownership in every query (IDOR), encryption at rest, validation, paging, limits,
// fail-closed errors, the internal API's caller rules and the gateway's session handling.
// Row locking itself is Postgres's job; infra/scripts/auth-flow.mjs runs concurrent adds
// against the real database.

const ALICE = '0b9e1c2a-4f5d-4e6a-8b7c-1d2e3f4a5b6c';
const BOB = '7c1d2e3f-4a5b-4c6d-8e7f-9a0b1c2d3e4f';

type Row = Record<string, unknown>;
let keys: MemoryKeyProvider;
let accountRows: Row[];
let txRows: Row[];
let accounts: AccountsService;
let service: TransactionsService;
let queries: string[];

/** Prisma's interactive transaction, with rollback: a throw puts every row back as it was. */
function fakeDb(): PrismaClient {
  const account = table(accountRows);
  const plain = table(txRows);
  const transaction = {
    ...plain,
    findMany: async ({ where, take }: { where: Row; take: number }) => {
      const hits = (await plain.findMany({ where })) as Row[];
      hits.sort((a, b) => (b.postedAt as Date).getTime() - (a.postedAt as Date).getTime() || String(b.id).localeCompare(String(a.id)));
      return hits.slice(0, take);
    },
  };
  // The two locking queries: values are [id, userId], each bound as a parameter.
  const $queryRaw = (strings: TemplateStringsArray, ...values: unknown[]) =>
    settle(() => {
      const sql = strings.join('?');
      queries.push(sql);
      const [id, userId] = values;
      const rows = sql.includes('portfolio.accounts') ? accountRows : txRows;
      return rows.filter((r) => r.id === id && r.userId === userId).map((r) => ({ id: r.id, amountMinor: r.amountMinor }));
    });
  const tx = { account, transaction, $queryRaw };
  return {
    ...tx,
    $transaction: async (work: (client: unknown) => Promise<unknown>) => {
      const saved = [structuredClone(accountRows), structuredClone(txRows)] as const;
      try {
        return await work(tx);
      } catch (error) {
        accountRows.splice(0, accountRows.length, ...saved[0]);
        txRows.splice(0, txRows.length, ...saved[1]);
        throw error;
      }
    },
  } as unknown as PrismaClient;
}

async function newAccount(owner: string, balanceMinor = '100000', currency = 'KES'): Promise<string> {
  const created = await accounts.create(owner, accountContract.createAccount.parse({ kind: 'mobile_money', name: 'M-Pesa', currency, balanceMinor }));
  return created.id;
}

const spend = (accountId: string, overrides: Row = {}): contract.CreateTransaction =>
  contract.createTransaction.parse({
    accountId,
    amountMinor: '-2500',
    description: 'Lunch at Java',
    counterparty: 'Java House',
    category: 'food',
    postedAt: '2026-12-10T12:30:00+03:00',
    ...overrides,
  });

async function balance(owner: string, accountId: string): Promise<string | undefined> {
  return (await accounts.list(owner)).find((a) => a.id === accountId)?.balanceMinor;
}

beforeEach(() => {
  keys = new MemoryKeyProvider();
  configureCrypto(keys, loadSuiteConfig());
  accountRows = [];
  txRows = [];
  queries = [];
  const db = fakeDb();
  accounts = new AccountsService(db);
  service = new TransactionsService(db, accounts);
});
afterEach(() => {
  resetCryptoForTests();
});

describe('TransactionsService', () => {
  it('records a transaction, moves the balance, and keeps the details encrypted', async () => {
    const id = await newAccount(ALICE);
    const { transaction, account } = await service.create(ALICE, spend(id));
    expect(transaction).toMatchObject({ accountId: id, amountMinor: '-2500', currency: 'KES', description: 'Lunch at Java', counterparty: 'Java House', category: 'food', source: 'manual', postedAt: '2026-12-10T09:30:00.000Z' });
    expect(account.balanceMinor).toBe('97500');
    await expect(balance(ALICE, id)).resolves.toBe('97500');

    const stored = JSON.stringify(txRows);
    for (const secret of ['2500', 'Lunch', 'Java']) expect(stored).not.toContain(secret);
    expect(txRows[0]).toMatchObject({ userId: ALICE, accountId: id, currency: 'KES', category: 'food' });
  });

  it("takes the currency from the account, whatever the app thinks", async () => {
    const id = await newAccount(ALICE, '0', 'USD');
    const { transaction } = await service.create(ALICE, spend(id, { amountMinor: '500', category: 'income' }));
    expect(transaction.currency).toBe('USD');
  });

  it('moves the balance by the difference on edit, and back on removal', async () => {
    const id = await newAccount(ALICE);
    const { transaction } = await service.create(ALICE, spend(id));
    const edited = await service.update(ALICE, { id: transaction.id, amountMinor: '-4000', description: 'Lunch and coffee', counterparty: null });
    expect(edited.transaction).toMatchObject({ amountMinor: '-4000', description: 'Lunch and coffee', counterparty: null });
    expect(edited.account.balanceMinor).toBe('96000');

    const recategorised = await service.update(ALICE, { id: transaction.id, category: 'entertainment' });
    expect(recategorised.account.balanceMinor).toBe('96000');

    const { account } = await service.remove(ALICE, transaction.id);
    expect(account.balanceMinor).toBe('100000');
    expect(txRows).toHaveLength(0);
  });

  it('locks the account, then the transaction, with bound parameters only', async () => {
    const id = await newAccount(ALICE);
    const { transaction } = await service.update(ALICE, { id: (await service.create(ALICE, spend(id))).transaction.id, amountMinor: '-1' });
    expect(transaction.amountMinor).toBe('-1');
    expect(queries.slice(-2).map((q) => q.match(/FROM (\S+)/)?.[1])).toEqual(['portfolio.accounts', 'portfolio.transactions']);
    for (const q of queries) {
      expect(q).toMatch(/FOR UPDATE/);
      expect(q).toMatch(/user_id = \?::uuid/);
    }
  });

  it('refuses a change that would push the balance past 18 digits, and writes nothing', async () => {
    const id = await newAccount(ALICE, '999999999999999990');
    await expect(service.create(ALICE, spend(id, { amountMinor: '10', category: 'income' }))).rejects.toMatchObject({ code: 'validation_failed', detail: 'balance_out_of_range' });
    expect(txRows).toHaveLength(0);
    await expect(balance(ALICE, id)).resolves.toBe('999999999999999990');
  });

  it('rolls the balance back when writing the transaction fails', async () => {
    const id = await newAccount(ALICE);
    const db = fakeDb() as unknown as { $transaction: (work: (client: Row) => Promise<unknown>) => Promise<unknown> };
    const failing = {
      ...db,
      transaction: { count: () => Promise.resolve(0) },
      $transaction: (work: (client: Row) => Promise<unknown>) =>
        db.$transaction((client) => work({ ...client, transaction: { create: () => Promise.reject(new Error('disk full')) } })),
    } as unknown as PrismaClient;
    await expect(new TransactionsService(failing, accounts).create(ALICE, spend(id))).rejects.toThrow('disk full');
    await expect(balance(ALICE, id)).resolves.toBe('100000');
    expect(txRows).toHaveLength(0);
  });

  it("cannot list, post to, change or remove another user's data (IDOR), and changes nothing", async () => {
    const bobsAccount = await newAccount(BOB);
    const { transaction } = await service.create(BOB, spend(bobsAccount));
    const before = JSON.stringify([accountRows, txRows]);

    await expect(service.create(ALICE, spend(bobsAccount))).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.update(ALICE, { id: transaction.id, amountMinor: '-1' })).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.remove(ALICE, transaction.id)).rejects.toMatchObject({ code: 'not_found' });
    await expect(service.list(ALICE, {})).resolves.toEqual({ transactions: [], more: false });
    await expect(service.list(ALICE, { accountId: bobsAccount })).resolves.toEqual({ transactions: [], more: false });
    expect(JSON.stringify([accountRows, txRows])).toBe(before);
  });

  it('pages newest first, by account and from a date', async () => {
    const mpesa = await newAccount(ALICE);
    const bank = await newAccount(ALICE);
    for (let day = 1; day <= 5; day += 1) {
      await service.create(ALICE, spend(day % 2 ? mpesa : bank, { postedAt: `2026-12-0${day}T08:00:00Z` }));
    }
    const first = await service.list(ALICE, { limit: 2 });
    expect(first.transactions.map((t) => t.postedAt.slice(8, 10))).toEqual(['05', '04']);
    expect(first.more).toBe(true);
    const last = first.transactions.at(-1);
    if (!last) throw new Error('empty page');
    const second = await service.list(ALICE, { limit: 10, before: { postedAt: last.postedAt, id: last.id } });
    expect(second.transactions.map((t) => t.postedAt.slice(8, 10))).toEqual(['03', '02', '01']);
    expect(second.more).toBe(false);

    expect((await service.list(ALICE, { accountId: mpesa })).transactions).toHaveLength(3);
    expect((await service.list(ALICE, { from: '2026-12-04T00:00:00Z' })).transactions).toHaveLength(2);
  });

  it(`refuses more than ${contract.MAX_TRANSACTIONS} transactions per user`, async () => {
    const id = await newAccount(ALICE);
    for (let i = 0; i < contract.MAX_TRANSACTIONS; i += 1) txRows.push({ id: `t${i}`, userId: ALICE });
    await expect(service.create(ALICE, spend(id))).rejects.toMatchObject({ code: 'forbidden', detail: 'transaction_limit' });
  });

  it('fails closed when a stored field was swapped between columns or users', async () => {
    const mine = await newAccount(ALICE);
    const theirs = await newAccount(BOB);
    await service.create(ALICE, spend(mine));
    await service.create(BOB, spend(theirs));
    const [alice, bob] = txRows as [Row, Row];

    const amount = alice.amountMinor;
    alice.amountMinor = bob.amountMinor;
    await expect(service.list(ALICE, {})).rejects.toMatchObject({ reason: 'decryption_failed' });
    alice.amountMinor = alice.description;
    await expect(service.list(ALICE, {})).rejects.toMatchObject({ reason: 'decryption_failed' });
    alice.amountMinor = amount;
    await expect(service.list(ALICE, {})).resolves.toBeDefined();
  });

  it('fails closed when the key is unavailable, and writes nothing', async () => {
    const id = await newAccount(ALICE);
    keys.failing = true;
    await expect(service.create(ALICE, spend(id))).rejects.toMatchObject({ reason: 'key_unavailable' });
    keys.failing = false;
    expect(txRows).toHaveLength(0);
    await expect(balance(ALICE, id)).resolves.toBe('100000');
  });
});

describe('transaction request validation (gateway and portfolio)', () => {
  const accountId = '11111111-1111-4111-8111-111111111111';
  const ok = { accountId, amountMinor: '-100', description: 'Fare', category: 'transport', postedAt: '2026-12-10T08:00:00Z' };

  it('accepts an ordinary transaction', () => {
    expect(contract.createTransaction.safeParse(ok).success).toBe(true);
    expect(contract.createTransaction.safeParse({ ...ok, description: 'Lunch @ Java – 2 people 🍛', counterparty: 'Mama Oliech' }).success).toBe(true);
  });

  it.each<[string, Row]>([
    ['a zero amount', { amountMinor: '0' }],
    ['a decimal amount', { amountMinor: '12.50' }],
    ['an amount as a JSON number', { amountMinor: -100 }],
    ['a 19-digit amount', { amountMinor: '1'.repeat(19) }],
    ['an unknown category', { category: 'crypto' }],
    ['an empty description', { description: '   ' }],
    ['a description over 100 characters', { description: 'x'.repeat(101) }],
    ['control characters', { description: 'Fare\u0000' }],
    ['a right-to-left override', { description: 'Fare‮gnp.exe' }],
    ['a date before 2000', { postedAt: '1999-12-31T23:59:59Z' }],
    ['a date weeks ahead', { postedAt: new Date(Date.now() + 30 * 86_400_000).toISOString() }],
    ['a date without a time zone', { postedAt: '2026-12-10T08:00:00' }],
    ['a currency (it comes from the account)', { currency: 'USD' }],
    ['a user id', { userId: BOB }],
    ['a malformed account id', { accountId: "1' OR '1'='1" }],
  ])('refuses %s', (_name, change) => {
    expect(contract.createTransaction.safeParse({ ...ok, ...change }).success).toBe(false);
  });

  it('refuses an update that changes nothing or moves the transaction to another account', () => {
    expect(contract.updateTransaction.safeParse({ id: accountId }).success).toBe(false);
    expect(contract.updateTransaction.safeParse({ id: accountId, accountId }).success).toBe(false);
    expect(contract.updateTransaction.safeParse({ id: accountId, counterparty: null }).success).toBe(true);
  });

  it(`caps a page at ${contract.MAX_PAGE}`, () => {
    expect(contract.listTransactions.safeParse({ limit: contract.MAX_PAGE + 1 }).success).toBe(false);
    expect(contract.listTransactions.safeParse({ limit: 0 }).success).toBe(false);
    expect(contract.listTransactions.safeParse({ before: { postedAt: '2026-12-10T08:00:00Z' } }).success).toBe(false);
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

describe("portfolio's internal transaction API", () => {
  let app: INestApplication;

  beforeEach(async () => {
    const moduleRef = await Test.createTestingModule({
      controllers: [TransactionsController],
      providers: [{ provide: TransactionsService, useValue: service }],
    }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    configureApp(app, new JsonLogger('portfolio'));
    await app.init();
  });
  afterEach(async () => {
    await app.close();
  });

  it('serves the gateway, for the user named in its token only', async () => {
    await service.create(ALICE, spend(await newAccount(ALICE)));
    await service.create(BOB, spend(await newAccount(BOB), { description: 'Bob fare' }));
    const token = tokenFrom('gateway', 'transactions.list', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer()).post('/internal/transactions/list').set('x-service-token', token).send({});
    expect(res.status).toBe(200);
    expect((res.body as contract.TransactionPage).transactions.map((t) => t.description)).toEqual(['Lunch at Java']);
  });

  it.each<[string, () => Record<string, string>]>([
    ['no token', () => ({})],
    ['a token from identity', () => ({ 'x-service-token': tokenFrom('identity', 'transactions.list', ALICE) })],
    ['a gateway token for another operation', () => ({ 'x-service-token': tokenFrom('gateway', 'transactions.remove', ALICE) })],
    ['a gateway token that names no user', () => ({ 'x-service-token': tokenFrom('gateway', 'transactions.list') })],
  ])('refuses %s with the safe error shape', async (_name, headers) => {
    await service.create(ALICE, spend(await newAccount(ALICE)));
    const h = headers();
    asPortfolio();
    const res = await request(app.getHttpServer()).post('/internal/transactions/list').set(h).send({});
    expect(res.status).toBe(401);
    expect(JSON.stringify(res.body)).not.toContain('Java');
  });

  it("answers not_found for another user's transaction and leaves the balance alone", async () => {
    const bobs = await newAccount(BOB);
    const { transaction } = await service.create(BOB, spend(bobs));
    const token = tokenFrom('gateway', 'transactions.remove', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer()).post('/internal/transactions/remove').set('x-service-token', token).send({ id: transaction.id });
    expect(res.status).toBe(404);
    expect(txRows).toHaveLength(1);
    await expect(balance(BOB, bobs)).resolves.toBe('97500');
  });

  it('validates the body again, even from the gateway', async () => {
    const id = await newAccount(ALICE);
    const token = tokenFrom('gateway', 'transactions.create', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer())
      .post('/internal/transactions')
      .set('x-service-token', token)
      .send({ ...spend(id), userId: BOB });
    expect(res.status).toBe(400);
    expect(txRows).toHaveLength(0);
  });
});

// ---------------------------------------------------------------- the gateway's transaction routes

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

describe("the gateway's transaction routes", () => {
  let portfolioCalls: unknown[][];
  let guard: DeviceSignatureGuard;
  let controller: GatewayTransactions;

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
    controller = new GatewayTransactions(portfolio);
  });

  const body = { accountId: '11111111-1111-4111-8111-111111111111', amountMinor: '-100', description: 'Fare', category: 'transport', postedAt: '2026-12-10T08:00:00Z' };

  it('sends portfolio the user from the session, never from the request', async () => {
    const req = signedRequest('POST', '/v1/transactions', JSON.stringify(body));
    await guard.canActivate(sessionContext(req));
    await controller.create(req, body);
    expect(portfolioCalls).toEqual([['POST', '/internal/transactions', 'transactions.create', { userId: ALICE, body }]]);
  });

  it('refuses a body that names a user, before calling portfolio', async () => {
    const named = { ...body, userId: BOB };
    const req = signedRequest('POST', '/v1/transactions', JSON.stringify(named));
    await guard.canActivate(sessionContext(req));
    await expect(controller.create(req, named)).rejects.toMatchObject({ code: 'validation_failed' });
    expect(portfolioCalls).toHaveLength(0);
  });

  it('refuses a request the guard did not verify', async () => {
    const req = signedRequest('POST', '/v1/transactions/list', '{}');
    await expect(controller.list(req, {})).rejects.toMatchObject({ code: 'unauthenticated' });
    expect(portfolioCalls).toHaveLength(0);
  });

  it('marks every transaction route no-store', () => {
    for (const name of ['list', 'create', 'update', 'remove'] as const) {
      const headers = Reflect.getMetadata('__headers__', Reflect.get(GatewayTransactions.prototype, name) as object) as { name: string; value: string }[];
      expect(headers).toContainEqual({ name: 'Cache-Control', value: 'no-store' });
    }
  });
});
