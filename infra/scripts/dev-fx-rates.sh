#!/usr/bin/env bash
# Local development only: loads fixed exchange rates into the local stack's portfolio.fx_rates,
# marked source 'fixture' (the app shows them as "test rates"). Not real rates. Phase 2 has no
# rate provider; Phase 4 adds one (threat model phase-2-display-currency).
#   ./infra/scripts/dev-fx-rates.sh
# Uses the local Postgres superuser through docker compose; nothing else can write this table.
set -euo pipefail
cd "$(dirname "$0")/.."

docker compose exec -T postgres psql -U postgres -d jamo -v ON_ERROR_STOP=1 -q <<'SQL'
INSERT INTO portfolio.fx_rates (currency, per_usd, source, as_of) VALUES
  ('KES', 129.25, 'fixture', now()),
  ('EUR', 0.95, 'fixture', now()),
  ('GBP', 0.79, 'fixture', now()),
  ('UGX', 3700, 'fixture', now()),
  ('TZS', 2500, 'fixture', now())
ON CONFLICT (currency) DO UPDATE SET per_usd = EXCLUDED.per_usd, source = EXCLUDED.source, as_of = EXCLUDED.as_of;
SQL
echo "Loaded fixture rates for KES, EUR, GBP, UGX and TZS (per 1 USD)."
