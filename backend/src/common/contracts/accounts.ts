import { z } from 'zod';

// DESIGN.md §8.1, §8.2 and the manual-accounts threat model: what the account routes accept.
// The gateway validates requests against these before forwarding; portfolio validates them
// again (defence in depth). Unknown fields are refused (strict objects).

export const ACCOUNT_KINDS = ['bank', 'mobile_money', 'sacco', 'chama', 'investment', 'other'] as const;
export type AccountKind = (typeof ACCOUNT_KINDS)[number];

/** Each user may hold at most this many accounts (denial of service, threat model). */
export const MAX_ACCOUNTS = 100;

const ISO_CURRENCIES: ReadonlySet<string> = new Set(Intl.supportedValuesOf('currency'));

const accountId = z.uuid();
const kind = z.enum(ACCOUNT_KINDS);
// Letters, marks, digits, spaces and everyday punctuation; no control or format characters.
export const ACCOUNT_NAME = z
  .string()
  .trim()
  .min(1)
  .max(60)
  .regex(/^[\p{L}\p{M}\p{N}][\p{L}\p{M}\p{N} '’.,()&/#+-]*$/u);
export const CURRENCY = z
  .string()
  .regex(/^[A-Z]{3}$/)
  .refine((code) => ISO_CURRENCIES.has(code));
// ADR-0014: integer minor units, sent as a decimal string so no JSON parser rounds it. Up to 18
// digits always fits a signed 64-bit integer (the app's Int64).
export const MINOR_UNITS = /^-?\d{1,18}$/;
// Validated as a string here so the gateway can forward it unchanged; portfolio turns it into a
// bigint (canonical form) before storing.
const balanceMinor = z.string().regex(MINOR_UNITS);

export const createAccount = z.strictObject({ kind, name: ACCOUNT_NAME, currency: CURRENCY, balanceMinor });
export const updateAccount = z
  .strictObject({ id: accountId, kind: kind.optional(), name: ACCOUNT_NAME.optional(), balanceMinor: balanceMinor.optional() })
  .refine((input) => input.kind !== undefined || input.name !== undefined || input.balanceMinor !== undefined);
export const removeAccount = z.strictObject({ id: accountId });

export type CreateAccount = z.infer<typeof createAccount>;
export type UpdateAccount = z.infer<typeof updateAccount>;

/** One account as the app sees it. The balance's currency never changes after creation. */
export interface AccountView {
  readonly id: string;
  readonly kind: AccountKind;
  readonly name: string;
  readonly currency: string;
  /** Integer minor units as a decimal string (ADR-0014). */
  readonly balanceMinor: string;
  readonly balanceAt: string;
}

export interface AccountList {
  readonly accounts: readonly AccountView[];
}
