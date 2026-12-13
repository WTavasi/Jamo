-- Phase 2, display currency (DESIGN.md §8.2, docs/security/threat-models/phase-2-display-currency.md).
-- The latest exchange rate per currency, against USD: per_usd is how many units of the currency
-- one US dollar buys, so a cross rate is per_usd(to) / per_usd(from) (ADR-0014). Not personal
-- data. Phase 2 has no provider and no route writes this table; locally,
-- infra/scripts/dev-fx-rates.sh loads fixed rates marked 'fixture'. Phase 4's provider adds
-- ingestion, history and its purge. portfolio_svc gets its privileges through the schema's
-- default privileges. Must match prisma/schema.prisma.

CREATE TABLE portfolio.fx_rates (
  currency char(3) PRIMARY KEY CHECK (currency ~ '^[A-Z]{3}$' AND currency <> 'USD'),
  per_usd  numeric(28, 12) NOT NULL CHECK (per_usd > 0),
  source   text NOT NULL CHECK (source ~ '^[a-z][a-z0-9-]{1,31}$'),
  as_of    timestamptz(3) NOT NULL
);
