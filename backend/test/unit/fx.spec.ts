import { generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { type ExecutionContext, type INestApplication } from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import { Test } from '@nestjs/testing';
import type { Request } from 'express';
import request from 'supertest';
import { AuthController as GatewayAuth } from '../../src/apps/gateway/auth.controller';
import { DeviceSignatureGuard } from '../../src/apps/gateway/device-signature.guard';
import type { EdgeStore } from '../../src/apps/gateway/edge-store';
import { FxController as GatewayFx } from '../../src/apps/gateway/fx.controller';
import { AuthService } from '../../src/apps/identity/auth.service';
import { FxController } from '../../src/apps/portfolio/fx.controller';
import { FxService } from '../../src/apps/portfolio/fx.service';
import { configureApp } from '../../src/common/bootstrap';
import * as auth from '../../src/common/contracts/auth';
import type { FxRates } from '../../src/common/contracts/fx';
import type { PrismaClient } from '../../src/common/db/prisma';
import type { InternalClient } from '../../src/common/internal-http/internal-client';
import type { Redis } from '../../src/common/redis/redis';
import { JsonLogger } from '../../src/common/logging/json-logger';
import {
  configureCrypto,
  configureServiceIdentity,
  encryptField,
  issueServiceToken,
  loadSuiteConfig,
  requestSigningInput,
  resetCryptoForTests,
} from '../../src/security/crypto';
import { DEVICE_SIGNED_KEY } from '../../src/security/policy/device-signed.decorator';
import { fakeDb, fakeRedis } from '../support/fake-identity';
import { MemoryKeyProvider } from '../support/memory-key-provider';

// docs/security/threat-models/phase-2-display-currency.md; DESIGN.md §16. Exchange rates are
// served exactly or not at all, the display currency changes only for the caller and only to
// an ISO 4217 code, and both routes need a device-signed session.

const ALICE = '0b9e1c2a-4f5d-4e6a-8b7c-1d2e3f4a5b6c';
const BOB = '7c1d2e3f-4a5b-4c6d-8e7f-9a0b1c2d3e4f';

interface RateRow {
  currency: string;
  perUsd: { toFixed: () => string };
  source: string;
  asOf: Date;
}
const rate = (currency: string, perUsd: string, asOf = new Date('2026-12-13T06:00:00Z'), source = 'fixture'): RateRow => ({
  currency,
  perUsd: { toFixed: () => perUsd },
  source,
  asOf,
});
const fxService = (rows: RateRow[]) => new FxService({ fxRate: { findMany: () => Promise.resolve(rows) } } as unknown as PrismaClient);

beforeEach(() => {
  configureCrypto(new MemoryKeyProvider(), loadSuiteConfig());
});
afterEach(() => {
  resetCryptoForTests();
});

describe('FxService', () => {
  it('serves each rate as an exact decimal string, trailing zeros removed', async () => {
    const rates = await fxService([rate('EUR', '0.950000000000'), rate('KES', '129.250000000000'), rate('JPY', '150.000000000000')]).list();
    expect(rates).toEqual({
      base: 'USD',
      rates: [
        { currency: 'EUR', perUsd: '0.95', source: 'fixture', asOf: '2026-12-13T06:00:00.000Z' },
        { currency: 'KES', perUsd: '129.25', source: 'fixture', asOf: '2026-12-13T06:00:00.000Z' },
        { currency: 'JPY', perUsd: '150', source: 'fixture', asOf: '2026-12-13T06:00:00.000Z' },
      ],
    });
  });

  it('leaves out a row it cannot serve exactly, rather than guess (fail closed)', async () => {
    const now = new Date('2026-12-13T12:00:00Z');
    const rates = await fxService([
      rate('KES', '129.25'),
      rate('XXQ', '1'),
      rate('USD', '1'),
      rate('EUR', '0'),
      rate('GBP', '1e-7'),
      rate('TZS', '2500', new Date('2026-12-14T00:00:00Z')),
    ]).list(now);
    expect(rates.rates.map((r) => r.currency)).toEqual(['KES']);
  });
});

describe('display currency validation (gateway and identity)', () => {
  it.each(['KES', 'USD', 'JPY'])('accepts %s', (code) => {
    expect(auth.setDisplayCurrency.safeParse({ displayCurrency: code }).success).toBe(true);
  });

  it.each<[string, unknown]>([
    ['an unknown code', { displayCurrency: 'ABC' }],
    ['lower case', { displayCurrency: 'kes' }],
    ['a number', { displayCurrency: 404 }],
    ['a user id as well', { displayCurrency: 'KES', userId: BOB }],
    ['nothing', {}],
  ])('refuses %s', (_name, body) => {
    expect(auth.setDisplayCurrency.safeParse(body).success).toBe(false);
  });

  it('sign-up refuses a code that is not ISO 4217', () => {
    const start = { email: 'a@example.com', preferredName: 'Ann', country: 'KE', locale: 'en-KE' };
    expect(auth.signupStart.safeParse({ ...start, displayCurrency: 'KES' }).success).toBe(true);
    expect(auth.signupStart.safeParse({ ...start, displayCurrency: 'ABC' }).success).toBe(false);
  });
});

describe('changing the display currency (identity)', () => {
  let db: ReturnType<typeof fakeDb>;
  let service: AuthService;

  beforeEach(async () => {
    db = fakeDb();
    service = new AuthService(db as unknown as PrismaClient, fakeRedis(new Map()) as unknown as Redis, {} as never, {} as never);
    for (const [id, status] of [
      [ALICE, 'active'],
      [BOB, 'active'],
    ] as const) {
      db.user.rows.push({
        id,
        status,
        country: 'KE',
        locale: 'en-KE',
        displayCurrency: 'KES',
        preferredName: JSON.stringify(await encryptField('Name', { table: 'users', column: 'preferred_name', ownerId: id })),
      });
    }
  });

  it("changes the caller's own currency and nobody else's", async () => {
    await expect(service.setDisplayCurrency(ALICE, 'USD')).resolves.toMatchObject({ displayCurrency: 'USD', preferredName: 'Name' });
    expect(db.user.rows.map((r) => r.displayCurrency)).toEqual(['USD', 'KES']);
  });

  it('refuses a user who is not active', async () => {
    const [alice] = db.user.rows as [Record<string, unknown>];
    alice.status = 'deleting';
    await expect(service.setDisplayCurrency(ALICE, 'USD')).rejects.toMatchObject({ code: 'unauthenticated' });
    expect(alice.displayCurrency).toBe('KES');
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

describe("portfolio's internal rates API", () => {
  let app: INestApplication;

  beforeEach(async () => {
    const service = fxService([rate('KES', '129.25')]);
    const moduleRef = await Test.createTestingModule({ controllers: [FxController], providers: [{ provide: FxService, useValue: service }] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    configureApp(app, new JsonLogger('portfolio'));
    await app.init();
  });
  afterEach(async () => {
    await app.close();
  });

  const asPortfolio = () => {
    configureServiceIdentity({ self: 'portfolio', privateKeyPem: portfolioKey.priv, trustedCallers: { gateway: gatewayKey.pub, identity: identityKey.pub } });
  };

  it('serves the gateway on behalf of a signed-in user', async () => {
    const token = tokenFrom('gateway', 'fx.list', ALICE);
    asPortfolio();
    const res = await request(app.getHttpServer()).get('/internal/fx').set('x-service-token', token);
    expect(res.status).toBe(200);
    expect((res.body as FxRates).rates).toHaveLength(1);
  });

  it.each<[string, () => Record<string, string>]>([
    ['no token', () => ({})],
    ['a token from identity', () => ({ 'x-service-token': tokenFrom('identity', 'fx.list', ALICE) })],
    ['a gateway token for another operation', () => ({ 'x-service-token': tokenFrom('gateway', 'goals.list', ALICE) })],
    ['a gateway token that names no user', () => ({ 'x-service-token': tokenFrom('gateway', 'fx.list') })],
  ])('refuses %s', async (_name, headers) => {
    const h = headers();
    asPortfolio();
    const res = await request(app.getHttpServer()).get('/internal/fx').set(h);
    expect(res.status).toBe(401);
  });
});

// ---------------------------------------------------------------- the gateway's routes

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

describe("the gateway's rate and display-currency routes", () => {
  let calls: unknown[][];
  let guard: DeviceSignatureGuard;
  let identity: InternalClient;
  let portfolio: InternalClient;

  beforeEach(() => {
    calls = [];
    const edge = { claimNonce: () => Promise.resolve(true), withinLimit: () => Promise.resolve(true) } as unknown as EdgeStore;
    const resolver = { call: () => Promise.resolve({ userId: ALICE, deviceId: 'd1', devicePublicKey: DEVICE_KEY }) } as unknown as InternalClient;
    const recorder = {
      call: (...args: unknown[]) => {
        calls.push(args);
        return Promise.resolve({});
      },
    } as unknown as InternalClient;
    identity = recorder;
    portfolio = recorder;
    guard = new DeviceSignatureGuard(new Reflector(), edge, resolver);
  });

  it('sends identity the user from the session, and refuses a body naming one', async () => {
    const controller = new GatewayAuth(identity);
    const body = { displayCurrency: 'USD' };
    const req = signedRequest('POST', '/v1/me/display-currency', JSON.stringify(body));
    await guard.canActivate(sessionContext(req));
    await controller.setDisplayCurrency(req, body);
    expect(calls).toEqual([['POST', '/internal/me/display-currency', 'profile.display-currency', { userId: ALICE, body }]]);
    await expect(controller.setDisplayCurrency(req, { ...body, userId: BOB })).rejects.toMatchObject({ code: 'validation_failed' });
    expect(calls).toHaveLength(1);
  });

  it('asks portfolio for rates on behalf of the session user; no-store', async () => {
    const controller = new GatewayFx(portfolio);
    const req = signedRequest('GET', '/v1/fx', '');
    await guard.canActivate(sessionContext(req));
    await controller.list(req);
    expect(calls).toEqual([['GET', '/internal/fx', 'fx.list', { userId: ALICE }]]);
    const headers = Reflect.getMetadata('__headers__', Reflect.get(GatewayFx.prototype, 'list') as object) as { name: string; value: string }[];
    expect(headers).toContainEqual({ name: 'Cache-Control', value: 'no-store' });
  });

  it('refuses requests the guard did not verify', async () => {
    await expect(new GatewayFx(portfolio).list(signedRequest('GET', '/v1/fx', ''))).rejects.toMatchObject({ code: 'unauthenticated' });
    await expect(new GatewayAuth(identity).setDisplayCurrency(signedRequest('POST', '/v1/me/display-currency', '{}'), {})).rejects.toMatchObject({
      code: 'unauthenticated',
    });
    expect(calls).toHaveLength(0);
  });
});
