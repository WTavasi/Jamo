import { z } from 'zod';
import { ACCOUNT_NAME, CURRENCY, MINOR_UNITS } from './accounts';

// DESIGN.md §8.2 and docs/security/threat-models/phase-2-goals.md: what the goal routes accept.
// Validated at the gateway and again in portfolio; strict objects.

/** Each user may hold at most this many goals (denial of service, threat model). */
export const MAX_GOALS = 50;

const id = z.uuid();
// ADR-0014: whole minor units as decimal strings. A target is above zero; saved is zero or more.
const targetMinor = z
  .string()
  .regex(MINOR_UNITS)
  .refine((value) => !value.startsWith('-') && !/^0+$/.test(value));
const savedMinor = z
  .string()
  .regex(MINOR_UNITS)
  .refine((value) => !value.startsWith('-'));
// A calendar date (no time zone), 2000 to 2100, and a real day of the month.
const dueDate = z.iso.date().refine((value) => value >= '2000-01-01' && value <= '2100-12-31');

export const createGoal = z.strictObject({
  name: ACCOUNT_NAME,
  targetMinor,
  currency: CURRENCY,
  savedMinor: savedMinor.optional(),
  linkedAccountId: id.optional(),
  dueDate: dueDate.optional(),
});

/** The currency is fixed once the goal exists. null clears the link or the due date. */
export const updateGoal = z
  .strictObject({
    id,
    name: ACCOUNT_NAME.optional(),
    targetMinor: targetMinor.optional(),
    savedMinor: savedMinor.optional(),
    linkedAccountId: id.nullable().optional(),
    dueDate: dueDate.nullable().optional(),
  })
  .refine((input) =>
    [input.name, input.targetMinor, input.savedMinor, input.linkedAccountId, input.dueDate].some((value) => value !== undefined),
  );

export const removeGoal = z.strictObject({ id });

export type CreateGoal = z.infer<typeof createGoal>;
export type UpdateGoal = z.infer<typeof updateGoal>;

export interface GoalView {
  readonly id: string;
  readonly name: string;
  readonly targetMinor: string;
  readonly savedMinor: string;
  readonly currency: string;
  readonly linkedAccountId: string | null;
  /** `YYYY-MM-DD`, or null. */
  readonly dueDate: string | null;
}

export interface GoalList {
  readonly goals: readonly GoalView[];
}
