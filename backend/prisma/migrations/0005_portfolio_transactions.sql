-- Phase 2, manual transactions (DESIGN.md §8.2, docs/security/threat-models/phase-2-transactions.md).
-- portfolio_svc gets SELECT, INSERT, UPDATE and DELETE through the schema's default privileges.
-- amount_minor, description and counterparty hold crypto-layer envelopes under the owner's
-- data key (ADR-0007, ADR-0012); the amount is signed integer minor units (ADR-0014): negative
-- is money out. currency is copied from the account when the row is written.
-- user_id is repeated (not only reached through the account) so every query can be scoped by
-- the owner in its own WHERE. Rows go with their account and with the user (cascade).
-- Must match prisma/schema.prisma.

CREATE TYPE portfolio."TransactionCategory" AS ENUM (
  'food', 'transport', 'housing', 'bills', 'shopping', 'health', 'education', 'entertainment',
  'family', 'savings', 'income', 'transfer', 'fees', 'other'
);
CREATE TYPE portfolio."TransactionSource" AS ENUM ('manual');

CREATE TABLE portfolio.transactions (
  id            uuid PRIMARY KEY,
  user_id       uuid NOT NULL REFERENCES identity.users (id) ON DELETE CASCADE,
  account_id    uuid NOT NULL REFERENCES portfolio.accounts (id) ON DELETE CASCADE,
  posted_at     timestamptz(3) NOT NULL,
  amount_minor  text NOT NULL CHECK (amount_minor LIKE '{"v":1,"suite":"fld-%' AND length(amount_minor) <= 4096),
  currency      char(3) NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  description   text NOT NULL CHECK (description LIKE '{"v":1,"suite":"fld-%' AND length(description) <= 4096),
  counterparty  text CHECK (counterparty LIKE '{"v":1,"suite":"fld-%' AND length(counterparty) <= 4096),
  category      portfolio."TransactionCategory" NOT NULL,
  source        portfolio."TransactionSource" NOT NULL DEFAULT 'manual',
  created_at    timestamptz(3) NOT NULL DEFAULT now()
);
-- Newest first, for the user and per account; id breaks ties so paging is stable.
CREATE INDEX transactions_user_posted ON portfolio.transactions (user_id, posted_at DESC, id DESC);
CREATE INDEX transactions_account_posted ON portfolio.transactions (account_id, posted_at DESC, id DESC);
