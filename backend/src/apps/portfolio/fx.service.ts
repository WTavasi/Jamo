import { CURRENCY } from '../../common/contracts/accounts';
import { type FxRates, type FxRateView, RATE } from '../../common/contracts/fx';
import type { PrismaClient } from '../../common/db/prisma';

// docs/security/threat-models/phase-2-display-currency.md. Rates are not personal data. A row
// that cannot be read exactly (bad code or number, a time in the future) is left out rather
// than served (ADR-0010); the app then leaves that currency out of converted totals.

const CLOCK_SKEW_MS = 5 * 60 * 1000;

export class FxService {
  constructor(private readonly db: PrismaClient) {}

  async list(now = new Date()): Promise<FxRates> {
    const rows = await this.db.fxRate.findMany({ orderBy: { currency: 'asc' } });
    const rates: FxRateView[] = [];
    for (const row of rows) {
      const perUsd = trimZeros(row.perUsd.toFixed());
      if (!CURRENCY.safeParse(row.currency).success || row.currency === 'USD' || !RATE.test(perUsd)) continue;
      if (row.asOf.getTime() > now.getTime() + CLOCK_SKEW_MS) continue;
      rates.push({ currency: row.currency, perUsd, source: row.source, asOf: row.asOf.toISOString() });
    }
    return { base: 'USD', rates };
  }
}

/** "129.250000000000" → "129.25"; "5.000" → "5". */
function trimZeros(value: string): string {
  return value.includes('.') ? value.replace(/\.?0+$/, '') : value;
}
