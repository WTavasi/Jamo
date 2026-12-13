import type { AccountView } from '../../common/contracts/accounts';
import { MINOR_UNITS } from '../../common/contracts/accounts';
import type {
  CreateTransaction,
  ListTransactions,
  TransactionCategory,
  TransactionChange,
  TransactionPage,
  TransactionRemoval,
  TransactionView,
  UpdateTransaction,
} from '../../common/contracts/transactions';
import { DEFAULT_PAGE, MAX_TRANSACTIONS } from '../../common/contracts/transactions';
import type { Prisma, PrismaClient, TransactionClient as Tx } from '../../common/db/prisma';
import { AppError } from '../../common/errors/app-error';
import { decodeEnvelope, decryptField, encodeEnvelope, encryptField, randomId } from '../../security/crypto';
import type { AccountsService } from './accounts.service';
import { VIEW_COLUMNS } from './accounts.service';

// docs/security/threat-models/phase-2-transactions.md. Every query is scoped by the owner in
// its own WHERE. A change to money locks the account row (FOR UPDATE) and adjusts its balance
// in the same database transaction as the transaction row, so concurrent requests cannot lose
// an update and a failure leaves both unchanged.

const TABLE = 'transactions';
type Column = 'amount_minor' | 'description' | 'counterparty';

const ROW_COLUMNS = {
  id: true,
  accountId: true,
  amountMinor: true,
  currency: true,
  description: true,
  counterparty: true,
  category: true,
  source: true,
  postedAt: true,
} as const;

interface TransactionRow {
  readonly id: string;
  readonly accountId: string;
  readonly amountMinor: string;
  readonly currency: string;
  readonly description: string;
  readonly counterparty: string | null;
  readonly category: TransactionCategory;
  readonly source: 'manual';
  readonly postedAt: Date;
}

/** A balance must stay within 18 digits (ADR-0014); otherwise nothing is written. */
function checkedBalance(value: bigint): string {
  const text = value.toString();
  if (!MINOR_UNITS.test(text)) throw new AppError('validation_failed', 'balance_out_of_range');
  return text;
}

export class TransactionsService {
  constructor(
    private readonly db: PrismaClient,
    private readonly accounts: AccountsService,
  ) {}

  async list(userId: string, input: ListTransactions): Promise<TransactionPage> {
    const limit = input.limit ?? DEFAULT_PAGE;
    const where: Prisma.TransactionWhereInput = { userId };
    if (input.accountId) where.accountId = input.accountId;
    if (input.from) where.postedAt = { gte: new Date(input.from) };
    if (input.before) {
      const at = new Date(input.before.postedAt);
      where.OR = [{ postedAt: { lt: at } }, { postedAt: at, id: { lt: input.before.id } }];
    }
    const rows = await this.db.transaction.findMany({
      where,
      select: ROW_COLUMNS,
      orderBy: [{ postedAt: 'desc' }, { id: 'desc' }],
      take: limit + 1,
    });
    const page = rows.slice(0, limit);
    return {
      transactions: await Promise.all(page.map((row) => this.view(row, userId))),
      more: rows.length > limit,
    };
  }

  async create(userId: string, input: CreateTransaction): Promise<TransactionChange> {
    if ((await this.db.transaction.count({ where: { userId } })) >= MAX_TRANSACTIONS) {
      throw new AppError('forbidden', 'transaction_limit');
    }
    const amount = BigInt(input.amountMinor).toString();
    const id = randomId();
    const sealed = {
      amountMinor: await this.seal(amount, 'amount_minor', userId),
      description: await this.seal(input.description, 'description', userId),
      counterparty: input.counterparty === undefined ? null : await this.seal(input.counterparty, 'counterparty', userId),
    };
    return this.db.$transaction(async (tx) => {
      const account = await this.adjust(tx, userId, input.accountId, BigInt(amount));
      await tx.transaction.create({
        data: {
          id,
          userId,
          accountId: input.accountId,
          postedAt: new Date(input.postedAt),
          currency: account.currency,
          category: input.category,
          ...sealed,
        },
      });
      const view: TransactionView = {
        id,
        accountId: input.accountId,
        amountMinor: amount,
        currency: account.currency,
        description: input.description,
        counterparty: input.counterparty ?? null,
        category: input.category,
        source: 'manual',
        postedAt: new Date(input.postedAt).toISOString(),
      };
      return { transaction: view, account };
    });
  }

  async update(userId: string, input: UpdateTransaction): Promise<TransactionChange> {
    const accountId = await this.accountOf(userId, input.id);
    const data: Prisma.TransactionUpdateManyMutationInput = {};
    if (input.description !== undefined) data.description = await this.seal(input.description, 'description', userId);
    if (input.counterparty !== undefined) {
      data.counterparty = input.counterparty === null ? null : await this.seal(input.counterparty, 'counterparty', userId);
    }
    if (input.category !== undefined) data.category = input.category;
    if (input.postedAt !== undefined) data.postedAt = new Date(input.postedAt);
    const newAmount = input.amountMinor === undefined ? undefined : BigInt(input.amountMinor);
    if (newAmount !== undefined) data.amountMinor = await this.seal(newAmount.toString(), 'amount_minor', userId);

    return this.db.$transaction(async (tx) => {
      // Lock order everywhere: account, then transaction.
      await this.lockAccount(tx, userId, accountId);
      const current = await this.lockedRow(tx, userId, input.id);
      const delta = newAmount === undefined ? 0n : newAmount - BigInt(await this.amountOf(current, userId));
      const account = await this.adjust(tx, userId, accountId, delta, { locked: true });
      const { count } = await tx.transaction.updateMany({ where: { id: input.id, userId }, data });
      if (count !== 1) throw new AppError('not_found', 'transaction_not_found');
      const row = await tx.transaction.findFirst({ where: { id: input.id, userId }, select: ROW_COLUMNS });
      if (!row) throw new AppError('not_found', 'transaction_not_found');
      return { transaction: await this.view(row, userId), account };
    });
  }

  async remove(userId: string, id: string): Promise<TransactionRemoval> {
    const accountId = await this.accountOf(userId, id);
    return this.db.$transaction(async (tx) => {
      await this.lockAccount(tx, userId, accountId);
      const current = await this.lockedRow(tx, userId, id);
      const account = await this.adjust(tx, userId, accountId, -BigInt(await this.amountOf(current, userId)), { locked: true });
      const { count } = await tx.transaction.deleteMany({ where: { id, userId } });
      if (count !== 1) throw new AppError('not_found', 'transaction_not_found');
      return { account };
    });
  }

  // MARK: Balance

  /** The account a transaction belongs to (it never changes), or not_found for anyone else's. */
  private async accountOf(userId: string, id: string): Promise<string> {
    const row = await this.db.transaction.findFirst({ where: { id, userId }, select: { accountId: true } });
    if (!row) throw new AppError('not_found', 'transaction_not_found');
    return row.accountId;
  }

  private async lockAccount(tx: Tx, userId: string, accountId: string): Promise<void> {
    const rows = await tx.$queryRaw<{ id: string }[]>`
      SELECT id FROM portfolio.accounts
      WHERE id = ${accountId}::uuid AND user_id = ${userId}::uuid
      FOR UPDATE`;
    if (rows.length !== 1) throw new AppError('not_found', 'account_not_found');
  }

  private async lockedRow(tx: Tx, userId: string, id: string): Promise<{ amountMinor: string }> {
    const rows = await tx.$queryRaw<{ amountMinor: string }[]>`
      SELECT amount_minor AS "amountMinor" FROM portfolio.transactions
      WHERE id = ${id}::uuid AND user_id = ${userId}::uuid
      FOR UPDATE`;
    const [row] = rows;
    if (!row) throw new AppError('not_found', 'transaction_not_found');
    return row;
  }

  /** Moves the locked account's balance by `delta` and returns the account as the app sees it. */
  private async adjust(tx: Tx, userId: string, accountId: string, delta: bigint, options = { locked: false }): Promise<AccountView> {
    if (!options.locked) await this.lockAccount(tx, userId, accountId);
    const row = await tx.account.findFirst({ where: { id: accountId, userId }, select: VIEW_COLUMNS });
    if (!row) throw new AppError('not_found', 'account_not_found');
    if (delta === 0n) return this.accounts.view(row, userId);
    const current = await this.accounts.open(row.balanceMinor, 'balance_minor', userId);
    if (!MINOR_UNITS.test(current)) throw new AppError('internal_error', 'stored_balance_invalid');
    const next = checkedBalance(BigInt(current) + delta);
    const balanceMinor = await this.accounts.seal(next, 'balance_minor', userId);
    const balanceAt = new Date();
    const { count } = await tx.account.updateMany({ where: { id: accountId, userId }, data: { balanceMinor, balanceAt } });
    if (count !== 1) throw new AppError('not_found', 'account_not_found');
    return this.accounts.view({ ...row, balanceMinor, balanceAt }, userId);
  }

  // MARK: Fields

  private async amountOf(row: { amountMinor: string }, userId: string): Promise<string> {
    const amount = await this.open(row.amountMinor, 'amount_minor', userId);
    if (!MINOR_UNITS.test(amount)) throw new AppError('internal_error', 'stored_amount_invalid');
    return amount;
  }

  private async seal(value: string, column: Column, ownerId: string): Promise<string> {
    return encodeEnvelope(await encryptField(value, { table: TABLE, column, ownerId }));
  }

  private async open(stored: string, column: Column, ownerId: string): Promise<string> {
    return decryptField(decodeEnvelope(stored), { table: TABLE, column, ownerId });
  }

  private async view(row: TransactionRow, userId: string): Promise<TransactionView> {
    const [amountMinor, description, counterparty] = await Promise.all([
      this.amountOf(row, userId),
      this.open(row.description, 'description', userId),
      row.counterparty === null ? null : this.open(row.counterparty, 'counterparty', userId),
    ]);
    return {
      id: row.id,
      accountId: row.accountId,
      amountMinor,
      currency: row.currency,
      description,
      counterparty,
      category: row.category,
      source: row.source,
      postedAt: row.postedAt.toISOString(),
    };
  }
}
