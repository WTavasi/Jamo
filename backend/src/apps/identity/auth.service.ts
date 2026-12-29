import type {
  CodeRecoveryStarted,
  DeviceRecoveryStarted,
  DeviceRecoveryStatus,
  DeviceSummary,
  RecoverCodeStart,
  RecoverDeviceStart,
  RecoveryStarted,
  Profile,
  RecoveryCodes,
  ResolvedSession,
  SecurityOverview,
  SignedIn,
  SignIn,
  SignupCompleted,
  SignupStart,
  SignupStarted,
  TotpSetup,
} from '../../common/contracts/auth';
import type { ExportedIdentity } from '../../common/contracts/export';
import type { PrismaClient, TransactionClient } from '../../common/db/prisma';
import { AppError } from '../../common/errors/app-error';
import { type Redis, redisCall } from '../../common/redis/redis';
import {
  checkNewPassword,
  decryptField,
  encryptField,
  hashPassword,
  isDevicePublicKey,
  keyedHash,
  newRecoveryCode,
  newTotpSecret,
  randomDigits,
  randomId,
  randomToken,
  verifyPassword,
  verifyTotp,
} from '../../security/crypto';
import type { AuditClient } from './audit-client';
import type { MailOutbox } from './mail-outbox';

// DESIGN.md §5: sign-up, sign-in and sessions. Rules that apply throughout:
// - every failure a client sees is one generic error (§5.7); the reason goes to the audit log;
// - an email address that already has an account behaves exactly like a new one (no
//   enumeration): the owner gets an "account exists" email instead of a code;
// - sign-up progress lives in identity's Redis for at most 30 minutes, bound to the device key
//   that started it.

const SIGNUP_TTL_S = 30 * 60;
const MAX_ATTEMPTS = 5;
const FAILURE_WINDOW_S = 15 * 60;
const MAX_SIGN_IN_FAILURES = 5;
const RECOVERY_CODES = 10;
const SESSION_IDLE_MS = 7 * 24 * 60 * 60 * 1000;
const SESSION_ABSOLUTE_MS = 30 * 24 * 60 * 60 * 1000;
const LAST_USED_GRANULARITY_MS = 60 * 1000;
// DESIGN.md §5.4 and §9.4.
const STEP_UP_FRESH_MS = 5 * 60 * 1000;
const COOLING_OFF_MS = 24 * 60 * 60 * 1000;
const MAX_STEP_UP_FAILURES = 5;
// DESIGN.md §5.5, §9.4 and ADR-0027.
const RECOVERY_TTL_S = 30 * 60;
const MAX_RECOVERY_STARTS = 3;
const RECOVERY_STARTS_WINDOW_S = 24 * 60 * 60;
// DESIGN.md §6.2 and §9.4.
const MAX_EXPORTS = 3;
const EXPORTS_WINDOW_S = 24 * 60 * 60;
// ADR-0028.
const APPROVAL_TTL_S = 10 * 60;

type Stage = 'email' | 'password' | 'totp' | 'confirm';

interface SignupState {
  /** Null when the email already had an account: every later step fails. */
  readonly userId: string | null;
  readonly deviceKey: string;
  readonly stage: Stage;
  readonly codeHash: string;
  readonly attempts: number;
}

type RecoveryStage = 'confirm-authenticator' | 'email' | 'password' | 'awaiting-approval' | 'approved';

interface RecoveryState {
  /** Null when the email has no active account: every later step fails. */
  readonly userId: string | null;
  readonly emailLookup: string;
  readonly deviceKey: string;
  readonly method: 'recovery-code' | 'email' | 'device';
  readonly stage: RecoveryStage;
  readonly attempts: number;
  /** Code path: the recovery code to spend, and the new TOTP secret (crypto-layer ciphertext). */
  readonly recoveryCodeId?: string;
  readonly newTotpSecret?: string;
  /** Email path: keyed hash of the emailed code. Approval path: of the code the new device shows. */
  readonly codeHash?: string;
  /** Approval path: the new device's name (crypto-layer ciphertext), when it asked, and who approved. */
  readonly deviceName?: string;
  readonly requestedAt?: string;
  readonly approvedBy?: string;
}

const signupKey = (id: string) => `identity:signup:${id}`;
const recoveryKey = (id: string) => `identity:recovery:${id}`;
/** ADR-0028: the one open approval request of an account. */
const approvalKey = (userId: string) => `identity:recovery-approval:${userId}`;
const recoveryStartsKey = (emailLookup: string) => `identity:recovery-starts:${emailLookup}`;
const failuresKey = (emailLookup: string) => `identity:sign-in-failures:${emailLookup}`;
const stepUpFailuresKey = (tokenHash: string) => `identity:step-up-failures:${tokenHash}`;
const exportsKey = (userId: string) => `identity:exports:${userId}`;
const field = (table: string, column: string, ownerId: string) => ({ table, column, ownerId });
/** A conditional update that records `step` only if it is newer than the last used one. */
const unusedStep = (userId: string, step: number) => ({
  where: { userId, OR: [{ lastUsedStep: null }, { lastUsedStep: { lt: BigInt(step) } }] },
  data: { lastUsedStep: BigInt(step) },
});

export class AuthService {
  constructor(
    private readonly db: PrismaClient,
    private readonly redis: Redis,
    private readonly mail: MailOutbox,
    private readonly audit: AuditClient,
  ) {}

  // ------------------------------------------------------------------ sign-up

  private async pendingUserData(userId: string, input: SignupStart) {
    return {
      email: JSON.stringify(await encryptField(input.email, field('users', 'email', userId))),
      preferredName: JSON.stringify(await encryptField(input.preferredName, field('users', 'preferred_name', userId))),
      country: input.country,
      locale: input.locale,
      displayCurrency: input.displayCurrency,
    };
  }

  private async createPendingUser(emailLookup: string, input: SignupStart): Promise<string> {
    const userId = randomId();
    await this.db.user.create({
      data: { id: userId, emailLookup, status: 'pending_verification', ...(await this.pendingUserData(userId, input)) },
    });
    return userId;
  }

  /**
   * A restarted sign-up starts from nothing, on the same pending account. For a pending account
   * `created_at` is when its latest sign-up started, which is what the purge goes by. The update
   * matches only a row that is still pending: if the purge removed it (and shredded its key)
   * first, this returns null and a new account with a new key is created instead, so nothing
   * is ever left encrypted under a shredded key.
   */
  private async restartPendingSignup(userId: string, input: SignupStart): Promise<string | null> {
    const data = await this.pendingUserData(userId, input);
    return this.db.$transaction(async (tx) => {
      // Update (and so lock) the row first: credentials are cleared only while it is pending,
      // never for an account whose sign-up completed in the meantime.
      const updated = await tx.user.updateMany({
        where: { id: userId, status: 'pending_verification' },
        data: { ...data, createdAt: new Date() },
      });
      if (updated.count !== 1) return null;
      await tx.passwordCredential.deleteMany({ where: { userId } });
      await tx.totpFactor.deleteMany({ where: { userId } });
      return userId;
    });
  }

  async startSignup(input: SignupStart, deviceKey: string): Promise<SignupStarted> {
    if (!isDevicePublicKey(deviceKey)) throw new AppError('unauthenticated', 'device_key_invalid');
    const signupId = randomToken(32);
    const code = randomDigits(6);
    const emailLookup = await keyedHash(input.email, 'email-lookup');
    const existing = await this.db.user.findUnique({ where: { emailLookup }, select: { id: true, status: true } });

    let userId: string | null;
    if (existing && existing.status !== 'pending_verification') {
      userId = null;
      await this.mail.send({ template: 'account-exists', to: input.email });
    } else {
      userId = (existing && (await this.restartPendingSignup(existing.id, input))) ?? (await this.createPendingUser(emailLookup, input));
      await this.mail.send({ template: 'signup-code', to: input.email, name: input.preferredName, code });
    }

    const codeHash = await keyedHash(`${signupId}:${code}`, 'email-code');
    await this.saveSignup(signupId, { userId, deviceKey, stage: 'email', codeHash, attempts: 0 }, false);
    return { signupId };
  }

  async verifySignupEmail(signupId: string, code: string, deviceKey: string): Promise<void> {
    const state = await this.signupAt(signupId, 'email', deviceKey);
    const matches = (await keyedHash(`${signupId}:${code}`, 'email-code')) === state.codeHash;
    if (!matches || state.userId === null) return this.failSignupAttempt(signupId, state, 'signup.email_code');
    await this.saveSignup(signupId, { ...state, stage: 'password', attempts: 0 });
  }

  async setSignupPassword(signupId: string, password: string, deviceKey: string): Promise<void> {
    const state = await this.signupAt(signupId, 'password', deviceKey);
    const userId = this.realUser(state);
    if (checkNewPassword(password) !== null) throw new AppError('password_not_allowed', 'password_policy');
    const argon2idHash = await hashPassword(password);
    await this.db.passwordCredential.upsert({
      where: { userId },
      create: { userId, argon2idHash, updatedAt: new Date() },
      update: { argon2idHash, updatedAt: new Date() },
    });
    await this.saveSignup(signupId, { ...state, stage: 'totp' });
  }

  async startSignupTotp(signupId: string, deviceKey: string): Promise<TotpSetup> {
    const state = await this.signupAt(signupId, ['totp', 'confirm'], deviceKey);
    const userId = this.realUser(state);
    const user = await this.db.user.findUniqueOrThrow({ where: { id: userId }, select: { email: true } });
    const email = await decryptField(JSON.parse(user.email) as never, field('users', 'email', userId));
    const setup = newTotpSecret(email);
    const secret = JSON.stringify(await encryptField(setup.secret, field('totp_factors', 'secret', userId)));
    await this.db.totpFactor.upsert({
      where: { userId },
      create: { userId, secret },
      update: { secret, lastUsedStep: null, confirmedAt: null },
    });
    await this.saveSignup(signupId, { ...state, stage: 'confirm', attempts: 0 });
    return setup;
  }

  async completeSignup(signupId: string, totpCode: string, deviceName: string, deviceKey: string): Promise<SignupCompleted> {
    const state = await this.signupAt(signupId, 'confirm', deviceKey);
    const userId = this.realUser(state);
    const step = await this.checkTotp(userId, totpCode);
    if (step === null) return this.failSignupAttempt(signupId, state, 'signup.totp');

    const recoveryCodes = Array.from({ length: RECOVERY_CODES }, () => newRecoveryCode());
    const codeRows = await Promise.all(
      recoveryCodes.map(async (code) => ({ id: randomId(), userId, codeHash: await keyedHash(code, 'recovery-code') })),
    );
    const deviceId = randomId();
    const session = await this.newSession();
    const now = new Date();
    await this.db.$transaction([
      this.db.totpFactor.update({ where: { userId }, data: { lastUsedStep: BigInt(step), confirmedAt: now } }),
      this.db.recoveryCode.deleteMany({ where: { userId } }),
      this.db.recoveryCode.createMany({ data: codeRows }),
      this.db.device.create({
        data: {
          id: deviceId,
          userId,
          publicKey: deviceKey,
          name: JSON.stringify(await encryptField(deviceName, field('devices', 'name', userId))),
        },
      }),
      this.db.session.create({ data: { ...session.row, userId, deviceId } }),
      this.db.user.update({ where: { id: userId }, data: { status: 'active' } }),
    ]);
    await redisCall(() => this.redis.del(signupKey(signupId)));
    await this.audit.record('account.created', 'success', userId);
    return { sessionToken: session.token, expiresAt: session.row.expiresAt.toISOString(), recoveryCodes };
  }

  // ------------------------------------------------------------------ sign-in

  async signIn(input: SignIn, deviceKey: string): Promise<SignedIn> {
    if (!isDevicePublicKey(deviceKey)) throw new AppError('unauthenticated', 'device_key_invalid');
    const emailLookup = await keyedHash(input.email, 'email-lookup');
    const key = failuresKey(emailLookup);
    const failures = Number((await redisCall(() => this.redis.get(key))) ?? 0);
    const user = await this.db.user.findUnique({
      where: { emailLookup },
      select: { id: true, status: true, preferredName: true },
    });
    const active = user?.status === 'active' ? user : null;
    const credential = active
      ? await this.db.passwordCredential.findUnique({ where: { userId: active.id }, select: { argon2idHash: true } })
      : null;

    // Always pay for one Argon2id verification, so timing does not reveal accounts (ADR-0006).
    const passwordOk = await verifyPassword(input.password, credential?.argon2idHash ?? null);
    const locked = failures >= MAX_SIGN_IN_FAILURES;
    const step = active && passwordOk && !locked ? await this.checkTotp(active.id, input.totpCode) : null;
    const device = active && step !== null ? await this.db.device.findUnique({ where: { publicKey: deviceKey } }) : null;
    const deviceOk = device === null || (device.userId === active?.id && device.revokedAt === null);
    // Claim the code before anything else happens: of two sign-ins racing with one code, only
    // one gets past here (ADR-0005: TOTP codes are single-use).
    const claimed = active && step !== null && deviceOk ? await this.claimTotpStep(active.id, step) : false;

    if (!active || step === null || !deviceOk || !claimed) {
      await this.recordSignInFailure(key, failures, active, input.email);
      throw new AppError('unauthenticated', locked ? 'sign_in_locked' : 'sign_in_failed');
    }

    await redisCall(() => this.redis.del(key));
    const session = await this.newSession();
    let deviceId = device?.id;
    if (!deviceId) {
      deviceId = randomId();
      await this.db.device.create({
        data: {
          id: deviceId,
          userId: active.id,
          publicKey: deviceKey,
          name: JSON.stringify(await encryptField(input.deviceName, field('devices', 'name', active.id))),
          // §5.4: every device that joins an existing account starts in cooling-off.
          coolingOffUntil: new Date(Date.now() + COOLING_OFF_MS),
        },
      });
      const name = await decryptField(JSON.parse(active.preferredName) as never, field('users', 'preferred_name', active.id));
      await this.mail.send({ template: 'new-device', to: input.email, name, deviceName: input.deviceName });
    }
    await this.db.$transaction([
      this.db.device.update({ where: { id: deviceId }, data: { lastSeenAt: new Date() } }),
      this.db.session.create({ data: { ...session.row, userId: active.id, deviceId } }),
    ]);
    await this.audit.record('auth.sign_in', 'success', active.id);
    return { sessionToken: session.token, expiresAt: session.row.expiresAt.toISOString() };
  }


  // ------------------------------------------------------------------ recovery (§5.5, ADR-0027)

  /**
   * Lost authenticator: a recovery code plus the password. Checked like sign-in (one Argon2id
   * verification whatever happens, one generic error, the same per-account lockout). Nothing
   * changes yet: the answer is a new authenticator to confirm, and the code is spent only then.
   */
  async startCodeRecovery(input: RecoverCodeStart, deviceKey: string): Promise<CodeRecoveryStarted> {
    if (!isDevicePublicKey(deviceKey)) throw new AppError('unauthenticated', 'device_key_invalid');
    const { emailLookup, key, failures, active, passed, locked } = await this.checkRecoveryPassword(input.email, input.password);
    const codeHash = await keyedHash(input.recoveryCode, 'recovery-code');
    const code =
      active && passed
        ? await this.db.recoveryCode.findFirst({ where: { userId: active.id, codeHash, usedAt: null }, select: { id: true } })
        : null;
    const deviceFree = code ? await this.deviceKeyUnused(deviceKey) : false;
    if (!active || !code || !deviceFree) {
      await this.recordSignInFailure(key, failures, active, input.email);
      throw new AppError('unauthenticated', locked ? 'recovery_locked' : 'recovery_failed');
    }

    const setup = newTotpSecret(input.email);
    const recoveryId = randomToken(32);
    await this.saveRecovery(
      recoveryId,
      {
        userId: active.id,
        emailLookup,
        deviceKey,
        method: 'recovery-code',
        stage: 'confirm-authenticator',
        attempts: 0,
        recoveryCodeId: code.id,
        newTotpSecret: JSON.stringify(await encryptField(setup.secret, field('totp_factors', 'secret', active.id))),
      },
      false,
    );
    await this.countRecoveryStart(emailLookup);
    await this.audit.record('recovery.code_checked', 'success', active.id);
    return { recoveryId, ...setup };
  }

  /**
   * The first code from the new authenticator finishes the code path. In one transaction: the
   * recovery code is spent (only if still unused), the new secret replaces the old one, and the
   * device and its session are created. The device starts in cooling-off.
   */
  async completeCodeRecovery(recoveryId: string, totpCode: string, deviceName: string, deviceKey: string): Promise<SignedIn> {
    const state = await this.recoveryAt(recoveryId, 'recovery-code', 'confirm-authenticator', deviceKey);
    const userId = this.recoveringUser(state);
    if (!state.newTotpSecret || !state.recoveryCodeId) throw new AppError('validation_failed', 'recovery_not_found');
    const secret = await decryptField(JSON.parse(state.newTotpSecret) as never, field('totp_factors', 'secret', userId));
    const step = verifyTotp(secret, totpCode, null);
    if (step === null) return this.failRecoveryAttempt(recoveryId, state, 'recovery.authenticator');

    const recoveryCodeId = state.recoveryCodeId;
    const newSecret = state.newTotpSecret;
    return this.finishRecovery(recoveryId, state, deviceName, async (tx, now) => {
      const spent = await tx.recoveryCode.updateMany({
        where: { id: recoveryCodeId, userId, usedAt: null },
        data: { usedAt: now },
      });
      if (spent.count !== 1) throw new AppError('unauthenticated', 'recovery_code_spent');
      await tx.totpFactor.upsert({
        where: { userId },
        create: { userId, secret: newSecret, lastUsedStep: BigInt(step), confirmedAt: now },
        update: { secret: newSecret, lastUsedStep: BigInt(step), confirmedAt: now },
      });
    });
  }

  /**
   * Forgotten password: always answers the same way. Only an active account gets an email (with
   * a 6-digit code); for any other address nothing is sent and every later step fails.
   */
  async startEmailRecovery(email: string, deviceKey: string): Promise<RecoveryStarted> {
    if (!isDevicePublicKey(deviceKey)) throw new AppError('unauthenticated', 'device_key_invalid');
    const emailLookup = await keyedHash(email, 'email-lookup');
    await this.requireRecoveryStartsLeft(emailLookup);
    const user = await this.db.user.findUnique({ where: { emailLookup }, select: { id: true, status: true, preferredName: true } });
    const active = user?.status === 'active' ? user : null;
    const recoveryId = randomToken(32);
    const code = randomDigits(6);
    await this.saveRecovery(
      recoveryId,
      {
        userId: active?.id ?? null,
        emailLookup,
        deviceKey,
        method: 'email',
        stage: 'email',
        attempts: 0,
        codeHash: await keyedHash(`${recoveryId}:${code}`, 'email-code'),
      },
      false,
    );
    await this.countRecoveryStart(emailLookup);
    if (active) {
      const name = await decryptField(JSON.parse(active.preferredName) as never, field('users', 'preferred_name', active.id));
      await this.mail.send({ template: 'recovery-code', to: email, name, code });
    }
    return { recoveryId };
  }

  /**
   * The emailed code and a TOTP code, checked together: a wrong answer never says which part was
   * wrong. The TOTP code is single-use, and wrong answers count towards the sign-in lockout.
   */
  async verifyEmailRecovery(recoveryId: string, code: string, totpCode: string, deviceKey: string): Promise<void> {
    const state = await this.recoveryAt(recoveryId, 'email', 'email', deviceKey);
    const key = failuresKey(state.emailLookup);
    const failures = Number((await redisCall(() => this.redis.get(key))) ?? 0);
    const locked = failures >= MAX_SIGN_IN_FAILURES;
    const codeOk = (await keyedHash(`${recoveryId}:${code}`, 'email-code')) === state.codeHash;
    const step = state.userId !== null && codeOk && !locked ? await this.checkTotp(state.userId, totpCode) : null;
    const deviceFree = step !== null ? await this.deviceKeyUnused(deviceKey) : false;
    const claimed = state.userId !== null && step !== null && deviceFree ? await this.claimTotpStep(state.userId, step) : false;
    if (!claimed) {
      const user = state.userId
        ? await this.db.user.findFirst({ where: { id: state.userId, status: 'active' }, select: { id: true, preferredName: true } })
        : null;
      const to = user ? (await this.owner(user.id)).to : '';
      await this.recordSignInFailure(key, failures, user, to);
      return this.failRecoveryAttempt(recoveryId, state, 'recovery.email');
    }
    await this.saveRecovery(recoveryId, { ...state, stage: 'password', attempts: 0 });
  }

  /** A new password (same policy as sign-up) finishes the email path. */
  async completeEmailRecovery(recoveryId: string, password: string, deviceName: string, deviceKey: string): Promise<SignedIn> {
    const state = await this.recoveryAt(recoveryId, 'email', 'password', deviceKey);
    const userId = this.recoveringUser(state);
    if (checkNewPassword(password) !== null) throw new AppError('password_not_allowed', 'password_policy');
    const argon2idHash = await hashPassword(password);
    return this.finishRecovery(recoveryId, state, deviceName, async (tx, now) => {
      const changed = await tx.passwordCredential.updateMany({ where: { userId }, data: { argon2idHash, updatedAt: now } });
      if (changed.count !== 1) throw new AppError('unauthenticated', 'recovery_no_password');
    });
  }

  /**
   * ADR-0028, new device: email and password, checked exactly like the code path. Nothing
   * changes yet: the answer is a 6-digit code for the person to type on a settled device. An
   * account has one open request; a new one replaces it.
   */
  async startDeviceRecovery(input: RecoverDeviceStart, deviceKey: string): Promise<DeviceRecoveryStarted> {
    if (!isDevicePublicKey(deviceKey)) throw new AppError('unauthenticated', 'device_key_invalid');
    const { emailLookup, key, failures, active, passed, locked } = await this.checkRecoveryPassword(input.email, input.password);
    const deviceFree = active && passed ? await this.deviceKeyUnused(deviceKey) : false;
    if (!active || !deviceFree) {
      await this.recordSignInFailure(key, failures, active, input.email);
      throw new AppError('unauthenticated', locked ? 'recovery_locked' : 'recovery_failed');
    }

    const recoveryId = randomToken(32);
    const approvalCode = randomDigits(6);
    await this.saveRecovery(
      recoveryId,
      {
        userId: active.id,
        emailLookup,
        deviceKey,
        method: 'device',
        stage: 'awaiting-approval',
        attempts: 0,
        codeHash: await keyedHash(`${recoveryId}:${approvalCode}`, 'approval-code'),
        deviceName: JSON.stringify(await encryptField(input.deviceName, field('devices', 'name', active.id))),
        requestedAt: new Date().toISOString(),
      },
      false,
      APPROVAL_TTL_S,
    );
    const previous = await redisCall(async () => {
      const id = await this.redis.get(approvalKey(active.id));
      await this.redis.set(approvalKey(active.id), recoveryId, { expiration: { type: 'EX', value: APPROVAL_TTL_S } });
      return id;
    });
    if (previous !== null && previous !== recoveryId) await redisCall(() => this.redis.del(recoveryKey(previous)));
    await this.countRecoveryStart(emailLookup);
    await this.audit.record('recovery.device_requested', 'success', active.id);
    return { recoveryId, approvalCode };
  }

  /**
   * ADR-0028, new device: asked when the person taps Continue. Until a settled device approves,
   * the answer is "not yet". Then the device (in cooling-off) and its session are created, in one
   * transaction that also checks the approving device is still active.
   */
  async completeDeviceRecovery(recoveryId: string, deviceKey: string): Promise<DeviceRecoveryStatus> {
    const state = await this.recoveryAt(recoveryId, 'device', ['awaiting-approval', 'approved'], deviceKey);
    if (state.stage !== 'approved') return { approved: false };
    const userId = this.recoveringUser(state);
    const approvedBy = state.approvedBy;
    if (!state.deviceName || !approvedBy) throw new AppError('validation_failed', 'recovery_not_found');
    const deviceName = await decryptField(JSON.parse(state.deviceName) as never, field('devices', 'name', userId));
    const signedIn = await this.finishRecovery(recoveryId, state, deviceName, async (tx) => {
      const approver = await tx.device.findFirst({ where: { id: approvedBy, userId, revokedAt: null }, select: { id: true } });
      if (!approver) throw new AppError('unauthenticated', 'approver_removed');
    });
    return { approved: true, ...signedIn };
  }

  /**
   * ADR-0028, a settled device of the same account: the code the new device shows. The app asks
   * for Face ID or the app PIN first (the server cannot see that). Five wrong codes end the
   * request.
   */
  async approveDevice(userId: string, token: string, code: string): Promise<void> {
    const session = await this.currentSession(userId, token);
    this.requireSettled(session);
    const pending = await this.pendingApproval(userId);
    if (!pending) {
      await this.audit.record('recovery.device_approved', 'denied', userId);
      throw new AppError('not_found', 'approval_not_found');
    }
    const { recoveryId, state } = pending;
    if ((await keyedHash(`${recoveryId}:${code}`, 'approval-code')) !== state.codeHash) {
      const attempts = state.attempts + 1;
      if (attempts >= MAX_ATTEMPTS) await this.endApproval(userId, recoveryId);
      else await this.saveRecovery(recoveryId, { ...state, attempts });
      await this.audit.record('recovery.device_approved', 'failure', userId);
      throw new AppError('validation_failed', 'approval_code_wrong');
    }
    await this.saveRecovery(recoveryId, { ...state, stage: 'approved', attempts: 0, approvedBy: session.deviceId });
    await this.audit.record('recovery.device_approved', 'success', userId);
  }

  /** ADR-0028: any signed-in device may decline (it only takes access away). Idempotent. */
  async declineDevice(userId: string, token: string): Promise<void> {
    await this.currentSession(userId, token);
    const pending = await this.pendingApproval(userId);
    if (pending) {
      await this.endApproval(userId, pending.recoveryId);
      await this.audit.record('recovery.device_declined', 'success', userId);
    }
  }

  // ------------------------------------------------------------------ sessions

  /** ADR-0004: the session behind a token, or `unauthenticated` for anything not valid. */
  async resolveSession(token: string): Promise<ResolvedSession> {
    if (!/^[A-Za-z0-9_-]{43}$/.test(token)) throw new AppError('unauthenticated', 'session_token_malformed');
    const tokenHash = await keyedHash(token, 'session-token');
    const session = await this.db.session.findUnique({ where: { tokenHash } });
    const now = Date.now();
    if (
      !session ||
      session.revokedAt !== null ||
      session.expiresAt.getTime() <= now ||
      session.lastUsedAt.getTime() + SESSION_IDLE_MS <= now
    ) {
      throw new AppError('unauthenticated', 'session_invalid');
    }
    const [device, user] = await Promise.all([
      this.db.device.findUnique({ where: { id: session.deviceId }, select: { publicKey: true, revokedAt: true } }),
      this.db.user.findUnique({ where: { id: session.userId }, select: { status: true } }),
    ]);
    if (!device || device.revokedAt !== null || user?.status !== 'active') {
      throw new AppError('unauthenticated', 'session_device_or_user_invalid');
    }
    if (now - session.lastUsedAt.getTime() > LAST_USED_GRANULARITY_MS) {
      // The device list's "last active" follows the session, at the same one-minute granularity.
      await this.db.$transaction([
        this.db.session.update({ where: { tokenHash }, data: { lastUsedAt: new Date(now) } }),
        this.db.device.update({ where: { id: session.deviceId }, data: { lastSeenAt: new Date(now) } }),
      ]);
    }
    return { userId: session.userId, deviceId: session.deviceId, devicePublicKey: device.publicKey };
  }

  /** Signing out removes the device too: its key can never sign in again (§5.6). */
  async signOut(userId: string, token: string): Promise<void> {
    const tokenHash = await keyedHash(token, 'session-token');
    const session = await this.db.session.findFirst({ where: { tokenHash, userId }, select: { deviceId: true } });
    if (session) await this.revokeDevice(userId, session.deviceId);
    await this.audit.record('auth.sign_out', 'success', userId);
  }

  // ------------------------------------------------------------------ step-up and Security Centre

  /**
   * §5.4: a TOTP check makes the session fresh for 5 minutes. The session token rotates
   * (ADR-0004): the old one is revoked and a new one with the same absolute expiry is issued.
   * At most 5 wrong codes per 15 minutes per session (§9.4).
   */
  async stepUp(userId: string, token: string, totpCode: string): Promise<SignedIn> {
    const session = await this.currentSession(userId, token);
    const key = stepUpFailuresKey(session.tokenHash);
    const failures = Number((await redisCall(() => this.redis.get(key))) ?? 0);
    if (failures >= MAX_STEP_UP_FAILURES) {
      await this.audit.record('auth.step_up', 'denied', userId);
      throw new AppError('rate_limited', 'step_up_limit');
    }
    const step = await this.checkTotp(userId, totpCode);
    if (step === null) {
      await redisCall(async () => {
        await this.redis.incr(key);
        await this.redis.expire(key, FAILURE_WINDOW_S, 'NX');
      });
      await this.audit.record('auth.step_up', 'failure', userId);
      throw new AppError('validation_failed', 'step_up_wrong');
    }

    const next = await this.newSession();
    const now = new Date();
    await this.db.$transaction(async (tx) => {
      // Both updates are conditional, so two requests racing with one code or one token
      // cannot both succeed.
      const used = await tx.totpFactor.updateMany(unusedStep(userId, step));
      const revoked = await tx.session.updateMany({
        where: { tokenHash: session.tokenHash, userId, revokedAt: null },
        data: { revokedAt: now },
      });
      if (used.count !== 1 || revoked.count !== 1) throw new AppError('validation_failed', 'step_up_race');
      await tx.session.create({
        data: { ...next.row, userId, deviceId: session.deviceId, expiresAt: session.expiresAt },
      });
    });
    await redisCall(() => this.redis.del(key));
    await this.audit.record('auth.step_up', 'success', userId);
    return { sessionToken: next.token, expiresAt: session.expiresAt.toISOString() };
  }

  /** §14.8: the signed-in user's own devices and how many recovery codes are left. */
  async security(userId: string, token: string): Promise<SecurityOverview> {
    const session = await this.currentSession(userId, token);
    const [devices, recoveryCodesRemaining, pending] = await Promise.all([
      this.db.device.findMany({ where: { userId, revokedAt: null }, orderBy: { createdAt: 'asc' } }),
      this.db.recoveryCode.count({ where: { userId, usedAt: null } }),
      this.pendingApproval(userId),
    ]);
    const now = Date.now();
    const summaries: DeviceSummary[] = await Promise.all(
      devices.map(async (device) => ({
        id: device.id,
        name: await decryptField(JSON.parse(device.name) as never, field('devices', 'name', userId)),
        addedAt: device.createdAt.toISOString(),
        lastSeenAt: device.lastSeenAt.toISOString(),
        current: device.id === session.deviceId,
        coolingOffUntil:
          device.coolingOffUntil && device.coolingOffUntil.getTime() > now ? device.coolingOffUntil.toISOString() : null,
      })),
    );
    const approvalRequest =
      pending?.state.deviceName && pending.state.requestedAt
        ? {
            deviceName: await decryptField(JSON.parse(pending.state.deviceName) as never, field('devices', 'name', userId)),
            requestedAt: pending.state.requestedAt,
          }
        : null;
    return { devices: summaries, recoveryCodesRemaining, approvalRequest };
  }

  /**
   * §6.2: a device in cooling-off may remove only itself; a settled device may remove any of the
   * user's devices. Needs a fresh session, except to cancel a device still in cooling-off
   * (ADR-0027). Another user's device is simply not found.
   */
  async removeDevice(userId: string, token: string, deviceId: string): Promise<void> {
    const session = await this.currentSession(userId, token);
    if (deviceId !== session.deviceId) this.requireSettled(session);
    const target = await this.db.device.findFirst({
      where: { id: deviceId, userId, revokedAt: null },
      select: { name: true, coolingOffUntil: true },
    });
    if (!target) {
      await this.audit.record('device.removed', 'denied', userId);
      throw new AppError('not_found', 'device_not_found');
    }
    // ADR-0027: a settled device may cancel a device still in cooling-off without step-up, so
    // the owner can undo a recovery that replaced their authenticator. Anything else needs it.
    const cancelsNewDevice =
      deviceId !== session.deviceId && target.coolingOffUntil !== null && target.coolingOffUntil.getTime() > Date.now();
    if (!cancelsNewDevice) this.requireFresh(session);
    await this.revokeDevice(userId, deviceId);
    const deviceName = await decryptField(JSON.parse(target.name) as never, field('devices', 'name', userId));
    await this.mail.send({ template: 'device-removed', ...(await this.owner(userId)), deviceName });
    await this.audit.record('device.removed', 'success', userId);
  }

  /** §6.2: needs a fresh session on a settled device. The old codes stop working at once. */
  async newRecoveryCodes(userId: string, token: string): Promise<RecoveryCodes> {
    const session = await this.currentSession(userId, token);
    this.requireFresh(session);
    this.requireSettled(session);
    const recoveryCodes = Array.from({ length: RECOVERY_CODES }, () => newRecoveryCode());
    const codeRows = await Promise.all(
      recoveryCodes.map(async (code) => ({ id: randomId(), userId, codeHash: await keyedHash(code, 'recovery-code') })),
    );
    await this.db.$transaction([
      this.db.recoveryCode.deleteMany({ where: { userId } }),
      this.db.recoveryCode.createMany({ data: codeRows }),
    ]);
    await this.mail.send({ template: 'recovery-codes-changed', ...(await this.owner(userId)) });
    await this.audit.record('recovery_codes.regenerated', 'success', userId);
    return { recoveryCodes };
  }

  /**
   * §6.2: an export needs a fresh session on a settled device, at most 3 a day. Counted before
   * the check, so simultaneous requests cannot share the last one. Returns what identity holds
   * about the user, field by field: never a secret or its hash.
   */
  async authoriseExport(userId: string, token: string): Promise<ExportedIdentity> {
    const session = await this.currentSession(userId, token);
    this.requireFresh(session);
    this.requireSettled(session);
    const user = await this.db.user.findUnique({ where: { id: userId } });
    if (user?.status !== 'active') throw new AppError('unauthenticated', 'user_not_active');

    const exports = await redisCall(async () => {
      const count = await this.redis.incr(exportsKey(userId));
      await this.redis.expire(exportsKey(userId), EXPORTS_WINDOW_S, 'NX');
      return count;
    });
    if (exports > MAX_EXPORTS) {
      await this.audit.record('data.exported', 'denied', userId);
      throw new AppError('rate_limited', 'export_daily_limit');
    }

    const devices = await this.db.device.findMany({ where: { userId, revokedAt: null }, orderBy: { createdAt: 'asc' } });
    const result: ExportedIdentity = {
      exportedAt: new Date().toISOString(),
      profile: {
        email: await decryptField(JSON.parse(user.email) as never, field('users', 'email', userId)),
        preferredName: await decryptField(JSON.parse(user.preferredName) as never, field('users', 'preferred_name', userId)),
        country: user.country,
        locale: user.locale,
        displayCurrency: user.displayCurrency,
        memberSince: user.createdAt.toISOString(),
      },
      devices: await Promise.all(
        devices.map(async (device) => ({
          name: await decryptField(JSON.parse(device.name) as never, field('devices', 'name', userId)),
          addedAt: device.createdAt.toISOString(),
          lastSeenAt: device.lastSeenAt.toISOString(),
          lastCountry: device.lastCountry,
        })),
      ),
    };
    // ADR-0011: recorded before the data is returned; if it cannot be, the export fails.
    await this.audit.record('data.exported', 'success', userId);
    return result;
  }

  async profile(userId: string): Promise<Profile> {
    const user = await this.db.user.findUnique({ where: { id: userId } });
    if (user?.status !== 'active') throw new AppError('unauthenticated', 'user_not_active');
    return {
      preferredName: await decryptField(JSON.parse(user.preferredName) as never, field('users', 'preferred_name', userId)),
      country: user.country,
      locale: user.locale,
      displayCurrency: user.displayCurrency,
    };
  }

  /** Phase 2: an active user changes their own display currency (no step-up, DESIGN.md §6.2). */
  async setDisplayCurrency(userId: string, displayCurrency: string): Promise<Profile> {
    const { count } = await this.db.user.updateMany({ where: { id: userId, status: 'active' }, data: { displayCurrency } });
    if (count !== 1) throw new AppError('unauthenticated', 'user_not_active');
    return this.profile(userId);
  }

  // ------------------------------------------------------------------ helpers

  /**
   * The caller's session and device, read again from the database (the gateway resolved it
   * moments ago; this re-checks ownership and validity rather than trusting that).
   */
  private async currentSession(userId: string, token: string): Promise<CurrentSession> {
    const tokenHash = await keyedHash(token, 'session-token');
    const session = await this.db.session.findFirst({
      where: { tokenHash, userId, revokedAt: null, expiresAt: { gt: new Date() } },
    });
    const device = session
      ? await this.db.device.findFirst({
          where: { id: session.deviceId, userId, revokedAt: null },
          select: { coolingOffUntil: true },
        })
      : null;
    if (!session || !device) throw new AppError('unauthenticated', 'session_invalid');
    return {
      tokenHash,
      deviceId: session.deviceId,
      authenticatedAt: session.authenticatedAt,
      expiresAt: session.expiresAt,
      coolingOffUntil: device.coolingOffUntil,
    };
  }

  private requireFresh(session: CurrentSession): void {
    if (Date.now() - session.authenticatedAt.getTime() > STEP_UP_FRESH_MS) {
      throw new AppError('step_up_required', 'session_not_fresh');
    }
  }

  private requireSettled(session: CurrentSession): void {
    if (session.coolingOffUntil !== null && session.coolingOffUntil.getTime() > Date.now()) {
      throw new AppError('cooling_off', 'device_cooling_off');
    }
  }

  /** Revokes the device and every session on it, in one transaction. */
  private async revokeDevice(userId: string, deviceId: string): Promise<void> {
    const now = new Date();
    await this.db.$transaction([
      this.db.device.updateMany({ where: { id: deviceId, userId, revokedAt: null }, data: { revokedAt: now } }),
      this.db.session.updateMany({ where: { deviceId, userId, revokedAt: null }, data: { revokedAt: now } }),
    ]);
  }

  /** Where security emails for the account go. */
  private async owner(userId: string): Promise<{ to: string; name: string }> {
    const user = await this.db.user.findUniqueOrThrow({ where: { id: userId }, select: { email: true, preferredName: true } });
    const [to, name] = await Promise.all([
      decryptField(JSON.parse(user.email) as never, field('users', 'email', userId)),
      decryptField(JSON.parse(user.preferredName) as never, field('users', 'preferred_name', userId)),
    ]);
    return { to, name };
  }

  private async newSession(): Promise<{ token: string; row: Omit<SessionRow, 'userId' | 'deviceId'> }> {
    const token = randomToken(32);
    const now = new Date();
    return {
      token,
      row: {
        tokenHash: await keyedHash(token, 'session-token'),
        aal: 2,
        authenticatedAt: now,
        lastUsedAt: now,
        expiresAt: new Date(now.getTime() + SESSION_ABSOLUTE_MS),
      },
    };
  }

  private async checkTotp(userId: string, code: string): Promise<number | null> {
    const factor = await this.db.totpFactor.findUnique({ where: { userId } });
    if (!factor) return null;
    const secret = await decryptField(JSON.parse(factor.secret) as never, field('totp_factors', 'secret', userId));
    const last = factor.lastUsedStep === null ? null : Number(factor.lastUsedStep);
    return verifyTotp(secret, code, last);
  }

  /** Marks the step used if no later or equal step was used first; false if another request won. */
  private async claimTotpStep(userId: string, step: number): Promise<boolean> {
    return (await this.db.totpFactor.updateMany(unusedStep(userId, step))).count === 1;
  }

  private async recordSignInFailure(
    key: string,
    failures: number,
    user: { id: string; preferredName: string } | null,
    email: string,
  ): Promise<void> {
    const count = await redisCall(async () => {
      const value = await this.redis.incr(key);
      // NX on every failure: a crash between the two commands can never leave a counter
      // without an expiry (which would lock the account for good).
      await this.redis.expire(key, FAILURE_WINDOW_S, 'NX');
      return value;
    });
    if (user && failures < MAX_SIGN_IN_FAILURES && count >= MAX_SIGN_IN_FAILURES) {
      const name = await decryptField(JSON.parse(user.preferredName) as never, field('users', 'preferred_name', user.id));
      await this.mail.send({ template: 'sign-in-locked', to: email, name });
    }
    await this.audit.record('auth.sign_in', 'failure', user?.id);
  }

  /** True if no device, on any account and revoked or not, has used this key (keys are single-account). */
  private async deviceKeyUnused(deviceKey: string): Promise<boolean> {
    return (await this.db.device.findUnique({ where: { publicKey: deviceKey }, select: { id: true } })) === null;
  }

  /**
   * The end of every recovery path: the path's own change, then a new device in cooling-off and
   * its session, all in one transaction (fail closed: nothing is half done). Then the lockout
   * counter is cleared, the owner is emailed and the event is audited.
   */
  private async finishRecovery(
    recoveryId: string,
    state: RecoveryState,
    deviceName: string,
    change: (tx: TransactionClient, now: Date) => Promise<void>,
  ): Promise<SignedIn> {
    const userId = this.recoveringUser(state);
    const session = await this.newSession();
    const deviceId = randomId();
    const name = JSON.stringify(await encryptField(deviceName, field('devices', 'name', userId)));
    await this.db.$transaction(async (tx) => {
      const now = new Date();
      const user = await tx.user.findFirst({ where: { id: userId, status: 'active' }, select: { id: true } });
      if (!user) throw new AppError('unauthenticated', 'recovery_user_inactive');
      await change(tx, now);
      await tx.device.create({
        data: {
          id: deviceId,
          userId,
          publicKey: state.deviceKey,
          name,
          lastSeenAt: now,
          coolingOffUntil: new Date(now.getTime() + COOLING_OFF_MS),
        },
      });
      await tx.session.create({ data: { ...session.row, userId, deviceId } });
    });
    await redisCall(async () => {
      await this.redis.del(recoveryKey(recoveryId));
      await this.redis.del(failuresKey(state.emailLookup));
    });
    if (state.method === 'device') await this.endApproval(userId, recoveryId);
    await this.mail.send({ template: 'recovery-used', ...(await this.owner(userId)), deviceName, method: state.method });
    const event = { 'recovery-code': 'code', email: 'email', device: 'device' }[state.method];
    await this.audit.record(`recovery.${event}_completed`, 'success', userId);
    return { sessionToken: session.token, expiresAt: session.row.expiresAt.toISOString() };
  }

  /**
   * The first step of the code and approval paths, checked like sign-in: the daily start limit,
   * one Argon2id verification whatever happens, and the sign-in lockout. `passed` is true only
   * for an active, unlocked account and the right password.
   */
  private async checkRecoveryPassword(email: string, password: string) {
    const emailLookup = await keyedHash(email, 'email-lookup');
    await this.requireRecoveryStartsLeft(emailLookup);
    const key = failuresKey(emailLookup);
    const failures = Number((await redisCall(() => this.redis.get(key))) ?? 0);
    const user = await this.db.user.findUnique({
      where: { emailLookup },
      select: { id: true, status: true, preferredName: true },
    });
    const active = user?.status === 'active' ? user : null;
    const credential = active
      ? await this.db.passwordCredential.findUnique({ where: { userId: active.id }, select: { argon2idHash: true } })
      : null;
    const passwordOk = await verifyPassword(password, credential?.argon2idHash ?? null);
    const locked = failures >= MAX_SIGN_IN_FAILURES;
    return { emailLookup, key, failures, active, locked, passed: active !== null && passwordOk && !locked };
  }

  /** ADR-0028: the account's open approval request, if it is still waiting. */
  private async pendingApproval(userId: string): Promise<{ recoveryId: string; state: RecoveryState } | null> {
    const recoveryId = await redisCall(() => this.redis.get(approvalKey(userId)));
    if (recoveryId === null) return null;
    const raw = await redisCall(() => this.redis.get(recoveryKey(recoveryId)));
    const state = raw === null ? null : (JSON.parse(raw) as RecoveryState);
    if (!state || state.userId !== userId || state.method !== 'device' || state.stage !== 'awaiting-approval') return null;
    return { recoveryId, state };
  }

  /** Removes an approval request and, if it is still the account's open one, the pointer to it. */
  private async endApproval(userId: string, recoveryId: string): Promise<void> {
    await redisCall(async () => {
      await this.redis.del(recoveryKey(recoveryId));
      if ((await this.redis.get(approvalKey(userId))) === recoveryId) await this.redis.del(approvalKey(userId));
    });
  }

  /** §9.4: at most 3 recoveries started per day per address, whether or not it has an account. */
  private async requireRecoveryStartsLeft(emailLookup: string): Promise<void> {
    const starts = Number((await redisCall(() => this.redis.get(recoveryStartsKey(emailLookup)))) ?? 0);
    if (starts >= MAX_RECOVERY_STARTS) {
      await this.audit.record('recovery.start', 'denied');
      throw new AppError('rate_limited', 'recovery_daily_limit');
    }
  }

  private async countRecoveryStart(emailLookup: string): Promise<void> {
    await redisCall(async () => {
      await this.redis.incr(recoveryStartsKey(emailLookup));
      await this.redis.expire(recoveryStartsKey(emailLookup), RECOVERY_STARTS_WINDOW_S, 'NX');
    });
  }

  private recoveringUser(state: RecoveryState): string {
    if (state.userId === null) throw new AppError('validation_failed', 'recovery_not_found');
    return state.userId;
  }

  private async recoveryAt(
    recoveryId: string,
    method: RecoveryState['method'],
    stages: RecoveryStage | RecoveryStage[],
    deviceKey: string,
  ): Promise<RecoveryState> {
    const raw = await redisCall(() => this.redis.get(recoveryKey(recoveryId)));
    const state = raw === null ? null : (JSON.parse(raw) as RecoveryState);
    const allowed = Array.isArray(stages) ? stages : [stages];
    if (!state || state.deviceKey !== deviceKey || state.method !== method || !allowed.includes(state.stage)) {
      throw new AppError('validation_failed', 'recovery_not_found');
    }
    return state;
  }

  private async saveRecovery(recoveryId: string, state: RecoveryState, keepTtl = true, ttlS = RECOVERY_TTL_S): Promise<void> {
    const value = JSON.stringify(state);
    await redisCall(() =>
      keepTtl
        ? this.redis.set(recoveryKey(recoveryId), value, { condition: 'XX', expiration: 'KEEPTTL' })
        : this.redis.set(recoveryKey(recoveryId), value, { expiration: { type: 'EX', value: ttlS } }),
    );
  }

  private async failRecoveryAttempt(recoveryId: string, state: RecoveryState, step: string): Promise<never> {
    const attempts = state.attempts + 1;
    if (attempts >= MAX_ATTEMPTS) await redisCall(() => this.redis.del(recoveryKey(recoveryId)));
    else await this.saveRecovery(recoveryId, { ...state, attempts });
    await this.audit.record(step, 'failure', state.userId ?? undefined);
    throw new AppError('unauthenticated', `${step}_wrong`);
  }

  private realUser(state: SignupState): string {
    if (state.userId === null) throw new AppError('validation_failed', 'signup_not_found');
    return state.userId;
  }

  private async signupAt(signupId: string, stages: Stage | Stage[], deviceKey: string): Promise<SignupState> {
    const raw = await redisCall(() => this.redis.get(signupKey(signupId)));
    const state = raw === null ? null : (JSON.parse(raw) as SignupState);
    const allowed = Array.isArray(stages) ? stages : [stages];
    if (!state || state.deviceKey !== deviceKey || !allowed.includes(state.stage)) {
      throw new AppError('validation_failed', 'signup_not_found');
    }
    return state;
  }

  private async saveSignup(signupId: string, state: SignupState, keepTtl = true): Promise<void> {
    const value = JSON.stringify(state);
    await redisCall(() =>
      keepTtl
        ? this.redis.set(signupKey(signupId), value, { condition: 'XX', expiration: 'KEEPTTL' })
        : this.redis.set(signupKey(signupId), value, { expiration: { type: 'EX', value: SIGNUP_TTL_S } }),
    );
  }

  private async failSignupAttempt(signupId: string, state: SignupState, step: string): Promise<never> {
    const attempts = state.attempts + 1;
    if (attempts >= MAX_ATTEMPTS) await redisCall(() => this.redis.del(signupKey(signupId)));
    else await this.saveSignup(signupId, { ...state, attempts });
    await this.audit.record(step, 'failure', state.userId ?? undefined);
    throw new AppError('validation_failed', `${step}_wrong`);
  }
}

interface CurrentSession {
  readonly tokenHash: string;
  readonly deviceId: string;
  readonly authenticatedAt: Date;
  readonly expiresAt: Date;
  readonly coolingOffUntil: Date | null;
}

interface SessionRow {
  tokenHash: string;
  userId: string;
  deviceId: string;
  aal: number;
  authenticatedAt: Date;
  lastUsedAt: Date;
  expiresAt: Date;
}
