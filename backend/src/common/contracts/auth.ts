import { z } from 'zod';
import { CURRENCY } from './accounts';

// DESIGN.md §5.1: what sign-up and sign-in accept. The gateway validates requests against
// these before forwarding; identity validates them again (defence in depth). Unknown fields
// are refused (strict objects).

const email = z.email().max(254).transform((value) => value.trim().toLowerCase());
// Letters, marks, spaces, apostrophes, hyphens and dots; no control or format characters.
const preferredName = z
  .string()
  .trim()
  .min(1)
  .max(60)
  .regex(/^[\p{L}\p{M}][\p{L}\p{M} '’.-]*$/u);
const deviceName = z
  .string()
  .trim()
  .min(1)
  .max(60)
  .regex(/^[\p{L}\p{M}\p{N} '’.()-]+$/u);
/** Server-generated, 32 random bytes in base64url. */
export const signupId = z.string().regex(/^[A-Za-z0-9_-]{43}$/);
const sixDigits = z.string().regex(/^\d{6}$/);
// Bounded here; the full policy (12+ characters, breach list) is applied by identity.
const password = z.string().min(1).max(512);

export const signupStart = z.strictObject({
  email,
  preferredName,
  country: z.string().regex(/^[A-Z]{2}$/),
  locale: z.string().regex(/^[a-z]{2,3}(-[A-Z]{2})?$/),
  displayCurrency: CURRENCY,
});
export const signupVerifyEmail = z.strictObject({ signupId, code: sixDigits });
export const signupPassword = z.strictObject({ signupId, password });
export const signupTotp = z.strictObject({ signupId });
export const signupComplete = z.strictObject({ signupId, totpCode: sixDigits, deviceName });
export const signIn = z.strictObject({ email, password, totpCode: sixDigits, deviceName });

// DESIGN.md §5.4 and §6.2: step-up and the Security Centre.
export const stepUp = z.strictObject({ totpCode: sixDigits });
export const removeDevice = z.strictObject({ deviceId: z.uuid() });

// DESIGN.md §5.5 and ADR-0027: account recovery. A recovery code is 10 characters from the
// crypto layer's alphabet, in two groups of five; the app sends it lowercase.
export const recoveryId = signupId;
const recoveryCode = z.string().regex(/^[0-9a-hjkmnp-tv-z]{5}-[0-9a-hjkmnp-tv-z]{5}$/);
export const recoverCodeStart = z.strictObject({ email, password, recoveryCode });
export const recoverCodeComplete = z.strictObject({ recoveryId, totpCode: sixDigits, deviceName });
export const recoverEmailStart = z.strictObject({ email });
export const recoverEmailVerify = z.strictObject({ recoveryId, code: sixDigits, totpCode: sixDigits });
export const recoverEmailComplete = z.strictObject({ recoveryId, password, deviceName });

// ADR-0028: approval from another device. The new device proves the password; a settled device
// types the code the new device shows.
export const recoverDeviceStart = z.strictObject({ email, password, deviceName });
export const recoverDeviceComplete = z.strictObject({ recoveryId });
export const approveDevice = z.strictObject({ code: sixDigits });

export type SignupStart = z.infer<typeof signupStart>;
export type RecoverCodeStart = z.infer<typeof recoverCodeStart>;
export type RecoverDeviceStart = z.infer<typeof recoverDeviceStart>;
export type SignIn = z.infer<typeof signIn>;

export interface SignupStarted {
  readonly signupId: string;
}
export interface TotpSetup {
  readonly secret: string;
  readonly uri: string;
}
export interface SignedIn {
  readonly sessionToken: string;
  readonly expiresAt: string;
}
export interface SignupCompleted extends SignedIn {
  /** Shown once; only keyed hashes are stored. */
  readonly recoveryCodes: readonly string[];
}
// Phase 2: the display currency can be changed at any time (DESIGN.md §6.2, no step-up).
export const setDisplayCurrency = z.strictObject({ displayCurrency: CURRENCY });

export interface Profile {
  readonly preferredName: string;
  readonly country: string;
  readonly locale: string;
  readonly displayCurrency: string;
}

export interface DeviceSummary {
  readonly id: string;
  readonly name: string;
  readonly addedAt: string;
  readonly lastSeenAt: string;
  /** The device this request came from. */
  readonly current: boolean;
  /** Set while the device is in its 24-hour cooling-off (§5.4). */
  readonly coolingOffUntil: string | null;
}
/** A new device asking to be approved (ADR-0028). */
export interface ApprovalRequest {
  readonly deviceName: string;
  readonly requestedAt: string;
}
/** What the Security Centre shows (§14.8). Only the signed-in user's own devices. */
export interface SecurityOverview {
  readonly devices: readonly DeviceSummary[];
  readonly recoveryCodesRemaining: number;
  readonly approvalRequest: ApprovalRequest | null;
}
export interface RecoveryCodes {
  /** Shown once; only keyed hashes are stored. The previous codes stop working. */
  readonly recoveryCodes: readonly string[];
}

export interface RecoveryStarted {
  readonly recoveryId: string;
}
/** The code path: the new authenticator to set up (§5.5). */
export interface CodeRecoveryStarted extends RecoveryStarted, TotpSetup {}
/** The approval path: the code the new device shows, to be typed on a settled device. */
export interface DeviceRecoveryStarted extends RecoveryStarted {
  readonly approvalCode: string;
}
/** Not approved yet, or approved and signed in. */
export type DeviceRecoveryStatus = { readonly approved: false } | ({ readonly approved: true } & SignedIn);

/** Identity's answer when the gateway resolves a session token. */
export interface ResolvedSession {
  readonly userId: string;
  readonly deviceId: string;
  readonly devicePublicKey: string;
}

/** Device public key (P-256 SPKI, base64url DER), as sent by the device before sign-in. */
export const devicePublicKey = z.string().regex(/^[A-Za-z0-9_-]{80,200}$/);
