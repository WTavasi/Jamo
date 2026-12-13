import { z } from 'zod';
import type { AccountView } from './accounts';
import { MINOR_UNITS } from './accounts';

// DESIGN.md §8.1, §8.2 and docs/security/threat-models/phase-2-transactions.md: what the
// transaction routes accept. Validated at the gateway and again in portfolio; strict objects.

export const TRANSACTION_CATEGORIES = [
  'food',
  'transport',
  'housing',
  'bills',
  'shopping',
  'health',
  'education',
  'entertainment',
  'family',
  'savings',
  'income',
  'transfer',
  'fees',
  'other',
] as const;
export type TransactionCategory = (typeof TRANSACTION_CATEGORIES)[number];

/** Each user may hold at most this many transactions (denial of service, threat model). */
export const MAX_TRANSACTIONS = 20_000;
export const DEFAULT_PAGE = 100;
export const MAX_PAGE = 200;

const EARLIEST = Date.UTC(2000, 0, 1);
const DAY_MS = 24 * 60 * 60 * 1000;

const id = z.uuid();
const category = z.enum(TRANSACTION_CATEGORIES);
// Free text, but no control, format, private-use or unassigned characters.
const text = (max: number) =>
  z
    .string()
    .trim()
    .min(1)
    .max(max)
    .regex(/^\P{C}+$/u);
const description = text(100);
const counterparty = text(60);
// ADR-0014: signed integer minor units as a decimal string; zero moves nothing and is refused.
const amountMinor = z
  .string()
  .regex(MINOR_UNITS)
  .refine((value) => !/^-?0+$/.test(value));
// An ISO 8601 instant from 2000 to one day ahead (time zones differ; nothing further out).
const postedAt = z.iso
  .datetime({ offset: true })
  .refine((value) => {
    const time = Date.parse(value);
    return time >= EARLIEST && time <= Date.now() + DAY_MS;
  });

export const createTransaction = z.strictObject({
  accountId: id,
  amountMinor,
  description,
  counterparty: counterparty.optional(),
  category,
  postedAt,
});

export const updateTransaction = z
  .strictObject({
    id,
    amountMinor: amountMinor.optional(),
    description: description.optional(),
    // null clears it.
    counterparty: counterparty.nullable().optional(),
    category: category.optional(),
    postedAt: postedAt.optional(),
  })
  .refine((input) =>
    [input.amountMinor, input.description, input.counterparty, input.category, input.postedAt].some((value) => value !== undefined),
  );

export const removeTransaction = z.strictObject({ id });

/** Newest first. `before` is the last row of the previous page; `from` limits to on or after a time. */
export const listTransactions = z.strictObject({
  accountId: id.optional(),
  from: z.iso.datetime({ offset: true }).optional(),
  before: z.strictObject({ postedAt: z.iso.datetime({ offset: true }), id }).optional(),
  limit: z.number().int().min(1).max(MAX_PAGE).optional(),
});

export type CreateTransaction = z.infer<typeof createTransaction>;
export type UpdateTransaction = z.infer<typeof updateTransaction>;
export type ListTransactions = z.infer<typeof listTransactions>;

export interface TransactionView {
  readonly id: string;
  readonly accountId: string;
  /** Signed integer minor units as a decimal string (ADR-0014); negative is money out. */
  readonly amountMinor: string;
  readonly currency: string;
  readonly description: string;
  readonly counterparty: string | null;
  readonly category: TransactionCategory;
  readonly source: 'manual';
  readonly postedAt: string;
}

export interface TransactionPage {
  readonly transactions: readonly TransactionView[];
  /** True when older transactions remain. */
  readonly more: boolean;
}

/** A change also returns the account, whose balance it moved. */
export interface TransactionChange {
  readonly transaction: TransactionView;
  readonly account: AccountView;
}

export interface TransactionRemoval {
  readonly account: AccountView;
}
