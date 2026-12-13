-- Phase 2, goals (DESIGN.md §8.2, docs/security/threat-models/phase-2-goals.md).
-- name, target_minor and saved_minor hold crypto-layer envelopes under the owner's data key
-- (ADR-0007, ADR-0012); amounts are integer minor units (ADR-0014). saved_minor is what the
-- user says is saved when the goal is not linked to an account.
-- The link names an account AND its owner, so the database itself refuses a goal that points
-- at someone else's account. Removing the account clears only the link.
-- Must match prisma/schema.prisma.

ALTER TABLE portfolio.accounts ADD CONSTRAINT accounts_id_user_id UNIQUE (id, user_id);

CREATE TABLE portfolio.goals (
  id                 uuid PRIMARY KEY,
  user_id            uuid NOT NULL REFERENCES identity.users (id) ON DELETE CASCADE,
  name               text NOT NULL CHECK (name LIKE '{"v":1,"suite":"fld-%' AND length(name) <= 4096),
  target_minor       text NOT NULL CHECK (target_minor LIKE '{"v":1,"suite":"fld-%' AND length(target_minor) <= 4096),
  saved_minor        text NOT NULL CHECK (saved_minor LIKE '{"v":1,"suite":"fld-%' AND length(saved_minor) <= 4096),
  currency           char(3) NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  linked_account_id  uuid,
  due_date           date CHECK (due_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
  created_at         timestamptz(3) NOT NULL DEFAULT now(),
  CONSTRAINT goals_linked_account FOREIGN KEY (linked_account_id, user_id)
    REFERENCES portfolio.accounts (id, user_id) ON DELETE SET NULL (linked_account_id)
);
CREATE INDEX goals_user_id ON portfolio.goals (user_id, created_at);
CREATE INDEX goals_linked_account_id ON portfolio.goals (linked_account_id);
