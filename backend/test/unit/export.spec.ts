import { generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import type { ExecutionContext } from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import type { Request } from 'express';
import { DeviceSignatureGuard } from '../../src/apps/gateway/device-signature.guard';
import type { EdgeStore } from '../../src/apps/gateway/edge-store';
import { ExportController } from '../../src/apps/gateway/export.controller';
import { AuthController } from '../../src/apps/identity/auth.controller';
import { AuthService } from '../../src/apps/identity/auth.service';
import { EXPORT_PAGE } from '../../src/common/contracts/export';
import type { TransactionPage, TransactionView } from '../../src/common/contracts/transactions';
import type { PrismaClient } from '../../src/common/db/prisma';
import { AppError } from '../../src/common/errors/app-error';
import type { InternalClient } from '../../src/common/internal-http/internal-client';
import type { Redis } from '../../src/common/redis/redis';
import {
  configureCrypto,
  encryptField,
  keyedHash,
  loadSuiteConfig,
  randomToken,
  requestSigningInput,
  resetCryptoForTests,
} from '../../src/security/crypto';
import { DEVICE_SIGNED_KEY } from '../../src/security/policy/device-signed.decorator';
import { SERVICE_CALL_KEY } from '../../src/security/policy/service-call.decorator';
import { fakeDb, fakeRedis } from '../support/fake-identity';
import { MemoryKeyProvider } from '../support/memory-key-provider';

// docs/security/threat-models/phase-2-export-data.md; DESIGN.md §6.2 and §16. Identity's policy
// (fresh, settled, 3 a day, audited, no secrets) and the gateway's order: nothing financial is
// read unless identity agrees, and an export is complete or fails.

const ALICE = '0b9e1c2a-4f5d-4e6a-8b7c-1d2e3f4a5b6c';
const BOB = '7c1d2e3f-4a5b-4c6d-8e7f-9a0b1c2d3e4f';
const MINUTE = 60_000;
const DAY = 24 * 60 * MINUTE;

describe('identity: authorising an export', () => {
  let db: ReturnType<typeof fakeDb>;
  let store: Map<string, string>;
  let audit: { record: jest.Mock };
  let service: AuthService;

  const enc = async (value: string, table: string, column: string, ownerId: string) =>
    JSON.stringify(await encryptField(value, { table, column, ownerId }));

  async function addSession(userId: string, deviceId: string, ageMs = 0): Promise<string> {
    const token = randomToken(32);
    const at = new Date(Date.now() - ageMs);
    db.session.rows.push({
      tokenHash: await keyedHash(token, 'session-token'),
      userId,
      deviceId,
      aal: 2,
      authenticatedAt: at,
      lastUsedAt: at,
      expiresAt: new Date(Date.now() + 20 * DAY),
      revokedAt: null,
    });
    return token;
  }

  beforeEach(async () => {
    configureCrypto(new MemoryKeyProvider(), loadSuiteConfig());
    db = fakeDb();
    store = new Map();
    audit = { record: jest.fn().mockResolvedValue(undefined) };
    service = new AuthService(db as unknown as PrismaClient, fakeRedis(store) as unknown as Redis, {} as never, audit as never);
    for (const [id, name] of [
      [ALICE, 'alice'],
      [BOB, 'bob'],
    ] as const) {
      db.user.rows.push({
        id,
        status: 'active',
        email: await enc(`${name}@example.com`, 'users', 'email', id),
        emailLookup: `lookup-${name}`,
        preferredName: await enc(name, 'users', 'preferred_name', id),
        country: 'KE',
        locale: 'en-KE',
        displayCurrency: 'KES',
        createdAt: new Date('2026-12-01T08:00:00Z'),
      });
      const added = new Date(Date.now() - 30 * DAY);
      db.device.rows.push({
        id: `${name}-old`,
        userId: id,
        publicKey: `key-${name}`,
        name: await enc(`${name} phone`, 'devices', 'name', id),
        createdAt: added,
        lastSeenAt: added,
        lastCountry: null,
        coolingOffUntil: null,
        revokedAt: null,
      });
    }
    db.device.rows.push({
      id: 'alice-new',
      userId: ALICE,
      name: await enc('new phone', 'devices', 'name', ALICE),
      createdAt: new Date(),
      lastSeenAt: new Date(),
      lastCountry: null,
      coolingOffUntil: new Date(Date.now() + 20 * 60 * MINUTE),
      revokedAt: null,
    });
  });
  afterEach(() => {
    resetCryptoForTests();
  });

  it("returns the user's own profile and devices, and records it", async () => {
    const result = await service.authoriseExport(ALICE, await addSession(ALICE, 'alice-old'));
    expect(result.profile).toEqual({
      email: 'alice@example.com',
      preferredName: 'alice',
      country: 'KE',
      locale: 'en-KE',
      displayCurrency: 'KES',
      memberSince: '2026-12-01T08:00:00.000Z',
    });
    expect(result.devices.map((d) => d.name)).toEqual(['alice phone', 'new phone']);
    expect(audit.record).toHaveBeenCalledWith('data.exported', 'success', ALICE);
  });

  it('never includes keys, hashes or lookups, or anyone else', async () => {
    const text = JSON.stringify(await service.authoriseExport(ALICE, await addSession(ALICE, 'alice-old')));
    for (const secret of ['key-alice', 'lookup-alice', 'tokenHash', 'bob', BOB]) expect(text).not.toContain(secret);
  });

  it('needs a step-up in the last 5 minutes, and a refusal does not count', async () => {
    await expect(service.authoriseExport(ALICE, await addSession(ALICE, 'alice-old', 6 * MINUTE))).rejects.toMatchObject({
      code: 'step_up_required',
    });
    expect(store.size).toBe(0);
  });

  it('refuses a device in its first 24 hours', async () => {
    await expect(service.authoriseExport(ALICE, await addSession(ALICE, 'alice-new'))).rejects.toMatchObject({ code: 'cooling_off' });
  });

  it("refuses another user's session token", async () => {
    await expect(service.authoriseExport(ALICE, await addSession(BOB, 'bob-old'))).rejects.toMatchObject({ code: 'unauthenticated' });
  });

  it('allows 3 a day per user, even when asked at once', async () => {
    const token = await addSession(ALICE, 'alice-old');
    const results = await Promise.allSettled(Array.from({ length: 5 }, () => service.authoriseExport(ALICE, token)));
    expect(results.filter((r) => r.status === 'fulfilled')).toHaveLength(3);
    await expect(service.authoriseExport(ALICE, token)).rejects.toMatchObject({ code: 'rate_limited' });
    expect(audit.record).toHaveBeenCalledWith('data.exported', 'denied', ALICE);
    await expect(service.authoriseExport(BOB, await addSession(BOB, 'bob-old'))).resolves.toBeDefined();
  });

  it('fails closed when it cannot be recorded, or when Redis is down', async () => {
    const token = await addSession(ALICE, 'alice-old');
    audit.record.mockRejectedValueOnce(new AppError('service_unavailable', 'audit_down'));
    await expect(service.authoriseExport(ALICE, token)).rejects.toMatchObject({ code: 'service_unavailable' });

    const down = { incr: () => Promise.reject(new Error('down')) } as unknown as Redis;
    const withoutRedis = new AuthService(db as unknown as PrismaClient, down, {} as never, audit as never);
    await expect(withoutRedis.authoriseExport(ALICE, token)).rejects.toMatchObject({ code: 'service_unavailable' });
  });

  it('is only for the gateway, for this one operation', () => {
    const rule: unknown = Reflect.getMetadata(SERVICE_CALL_KEY, Reflect.get(AuthController.prototype, 'authoriseExport') as object);
    expect(rule).toEqual([{ caller: 'gateway', op: 'export.authorise' }]);
  });
});

describe("the gateway's export route", () => {
  const device = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const deviceKey = device.publicKey.export({ format: 'der', type: 'spki' }).toString('base64url');
  const token = randomBytes(32).toString('base64url');
  const identityPart = { exportedAt: '2026-12-28T09:00:00.000Z', profile: { email: 'alice@example.com' }, devices: [] };

  let identityCall: jest.Mock;
  let portfolioCall: jest.Mock;
  let rows: TransactionView[];
  let controller: ExportController;
  let guard: DeviceSignatureGuard;

  function signedRequest(): Request {
    const timestamp = String(Math.floor(Date.now() / 1000));
    const nonce = randomBytes(16).toString('base64url');
    const path = '/v1/export';
    const raw = Buffer.from('{}');
    const input = requestSigningInput({ method: 'POST', path, timestamp, nonce, body: raw });
    const signature = sign('sha256', input, device.privateKey).toString('base64url');
    return {
      method: 'POST',
      path,
      originalUrl: path,
      headers: { 'x-jamo-timestamp': timestamp, 'x-jamo-nonce': nonce, 'x-jamo-signature': signature, authorization: `Bearer ${token}` },
      rawBody: raw,
      socket: { remoteAddress: '203.0.113.9' },
    } as unknown as Request;
  }

  async function verifiedRequest(): Promise<Request> {
    const req = signedRequest();
    const handler = () => undefined;
    Reflect.defineMetadata(DEVICE_SIGNED_KEY, 'session', handler);
    const context = { getHandler: () => handler, getClass: () => Object, switchToHttp: () => ({ getRequest: () => req }) };
    await guard.canActivate(context as unknown as ExecutionContext);
    return req;
  }

  /** Portfolio's keyset paging over `rows`. */
  function page(body: { limit: number; before?: { id: string } }): TransactionPage {
    const start = body.before ? rows.findIndex((t) => t.id === body.before?.id) + 1 : 0;
    return { transactions: rows.slice(start, start + body.limit), more: start + body.limit < rows.length };
  }

  beforeEach(() => {
    configureCrypto(new MemoryKeyProvider(), loadSuiteConfig());
    rows = Array.from({ length: 2 * EXPORT_PAGE + 1 }, (_, i) => ({ id: `t${i}`, postedAt: '2026-12-20T10:00:00.000Z' }) as TransactionView);
    identityCall = jest.fn().mockResolvedValue(identityPart);
    portfolioCall = jest.fn((_method: string, path: string, _op: string, call: { body: { limit: number } }) =>
      Promise.resolve(path.endsWith('/list') ? page(call.body) : { accounts: [{ id: 'a1' }], goals: [{ id: 'g1' }] }),
    );
    const edge = { claimNonce: () => Promise.resolve(true), withinLimit: () => Promise.resolve(true) } as unknown as EdgeStore;
    const resolver = { call: () => Promise.resolve({ userId: ALICE, deviceId: 'd1', devicePublicKey: deviceKey }) };
    guard = new DeviceSignatureGuard(new Reflector(), edge, resolver as unknown as InternalClient);
    controller = new ExportController({ call: identityCall } as unknown as InternalClient, { call: portfolioCall } as unknown as InternalClient);
  });
  afterEach(() => {
    resetCryptoForTests();
  });

  it('collects every page once, for the user from the session', async () => {
    const result = await controller.export(await verifiedRequest(), {});
    expect(result).toEqual({ ...identityPart, accounts: [{ id: 'a1' }], goals: [{ id: 'g1' }], transactions: rows });
    expect(identityCall).toHaveBeenCalledWith('POST', '/internal/export', 'export.authorise', {
      userId: ALICE,
      headers: { 'x-session-token': token },
    });
    for (const call of portfolioCall.mock.calls as unknown[][]) expect(call[3]).toMatchObject({ userId: ALICE });
  });

  it.each(['step_up_required', 'cooling_off', 'rate_limited', 'service_unavailable'] as const)(
    'reads nothing financial when identity answers %s',
    async (code) => {
      identityCall.mockRejectedValue(new AppError(code));
      await expect(controller.export(await verifiedRequest(), {})).rejects.toMatchObject({ code });
      expect(portfolioCall).not.toHaveBeenCalled();
    },
  );

  it('fails rather than return part of the data', async () => {
    const req = await verifiedRequest();
    portfolioCall.mockImplementation((_m: string, path: string) =>
      Promise.resolve(path.endsWith('/list') ? { transactions: [], more: true } : { accounts: [], goals: [] }),
    );
    await expect(controller.export(req, {})).rejects.toMatchObject({ code: 'service_unavailable' });

    portfolioCall.mockImplementation((_m: string, path: string) =>
      Promise.resolve(path.endsWith('/list') ? { transactions: [rows[0]], more: true } : { accounts: [], goals: [] }),
    );
    await expect(controller.export(req, {})).rejects.toMatchObject({ code: 'service_unavailable' });
  });

  it('refuses a body that names a user, before asking anyone', async () => {
    await expect(controller.export(await verifiedRequest(), { userId: BOB })).rejects.toMatchObject({ code: 'validation_failed' });
    expect(identityCall).not.toHaveBeenCalled();
  });

  it('refuses a request the guard did not verify', async () => {
    await expect(controller.export(signedRequest(), {})).rejects.toMatchObject({ code: 'unauthenticated' });
    expect(identityCall).not.toHaveBeenCalled();
  });

  it('is device-signed with a session, and no-store', () => {
    const handler = Reflect.get(ExportController.prototype, 'export') as object;
    expect(Reflect.getMetadata(DEVICE_SIGNED_KEY, handler)).toBe('session');
    expect(Reflect.getMetadata('__headers__', handler)).toContainEqual({ name: 'Cache-Control', value: 'no-store' });
  });
});
