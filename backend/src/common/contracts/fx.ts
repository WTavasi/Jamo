// Phase 2: exchange rates for converting totals on the phone (ADR-0014; threat model
// phase-2-display-currency). Rates are against USD; USD itself is implied (1).

export interface FxRateView {
  readonly currency: string;
  /** Units of `currency` per 1 USD, as an exact decimal string. */
  readonly perUsd: string;
  readonly source: string;
  readonly asOf: string;
}

export interface FxRates {
  readonly base: 'USD';
  readonly rates: readonly FxRateView[];
}

/** A plain positive decimal: no sign, exponent or spaces; at most 16 whole and 12 fraction digits. */
export const RATE = /^(?!0+(\.0+)?$)\d{1,16}(\.\d{1,12})?$/;
