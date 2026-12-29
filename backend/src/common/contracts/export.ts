import { z } from 'zod';
import type { AccountView } from './accounts';
import type { GoalView } from './goals';
import type { TransactionView } from './transactions';

// DESIGN.md §6.2 and docs/security/threat-models/phase-2-export-data.md.

/** Nothing to choose: whose data it is comes from the session. */
export const exportRequest = z.strictObject({});

/** Transactions fetched per internal call: the longest rows still fit its 64 KB limit. */
export const EXPORT_PAGE = 50;

export interface ExportedDevice {
  readonly name: string;
  readonly addedAt: string;
  readonly lastSeenAt: string;
  readonly lastCountry: string | null;
}

/** What identity holds about the user. Never secrets or their hashes. */
export interface ExportedIdentity {
  readonly exportedAt: string;
  readonly profile: {
    readonly email: string;
    readonly preferredName: string;
    readonly country: string;
    readonly locale: string;
    readonly displayCurrency: string;
    readonly memberSince: string;
  };
  readonly devices: readonly ExportedDevice[];
}

export interface DataExport extends ExportedIdentity {
  readonly accounts: readonly AccountView[];
  readonly transactions: readonly TransactionView[];
  readonly goals: readonly GoalView[];
}
