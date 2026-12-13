-- Phase 2, manual accounts (DESIGN.md §8.2, docs/security/threat-models/phase-2-manual-accounts.md).
-- The first table in the portfolio schema. portfolio_svc gets SELECT, INSERT, UPDATE and DELETE
-- through the schema's default privileges (infra/postgres/init/10-zones.sh).
-- name and balance_minor hold crypto-layer envelopes under the owner's data key (ADR-0007,
-- ADR-0012): the balance is the integer minor units (ADR-0014), encrypted, so the server
-- cannot sum balances and totals are worked out on the phone.
-- A manual account is deleted when the user removes it, and with the user (cascade).
-- Must match prisma/schema.prisma.

CREATE TYPE portfolio."AccountKind" AS ENUM ('bank', 'mobile_money', 'sacco', 'chama', 'investment', 'other');

CREATE TABLE portfolio.accounts (
  id            uuid PRIMARY KEY,
  user_id       uuid NOT NULL REFERENCES identity.users (id) ON DELETE CASCADE,
  kind          portfolio."AccountKind" NOT NULL,
  name          text NOT NULL CHECK (name LIKE '{"v":1,"suite":"fld-%' AND length(name) <= 4096),
  currency      char(3) NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  balance_minor text NOT NULL CHECK (balance_minor LIKE '{"v":1,"suite":"fld-%' AND length(balance_minor) <= 4096),
  balance_at    timestamptz(3) NOT NULL,
  created_at    timestamptz(3) NOT NULL DEFAULT now()
);
CREATE INDEX accounts_user_id ON portfolio.accounts (user_id, created_at);
