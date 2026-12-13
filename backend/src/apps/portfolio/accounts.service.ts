import type { AccountKind, AccountView, CreateAccount, UpdateAccount } from '../../common/contracts/accounts';
import { MAX_ACCOUNTS, MINOR_UNITS } from '../../common/contracts/accounts';
import type { PrismaClient } from '../../common/db/prisma';
import { AppError } from '../../common/errors/app-error';
import { decodeEnvelope, decryptField, encodeEnvelope, encryptField, randomId } from '../../security/crypto';

// DESIGN.md §6.2 and §8.2; docs/security/threat-models/phase-2-manual-accounts.md.
// Every query carries the owner from the service token in its `where` (authorise in the query
// itself). Name and balance are encrypted under the owner's data key; a row that does not
// decrypt fails the whole request, never returns partial data (ADR-0010).

const TABLE = 'accounts';

export interface AccountRow {
  readonly id: string;
  readonly kind: AccountKind;
  readonly name: string;
  readonly currency: string;
  readonly balanceMinor: string;
  readonly balanceAt: Date;
}

/** ADR-0014: the validated decimal string as a bigint, back in canonical form ("007" → "7", "-0" → "0"). */
export function minorUnits(value: string): string {
  return BigInt(value).toString();
}

export const VIEW_COLUMNS = { id: true, kind: true, name: true, currency: true, balanceMinor: true, balanceAt: true } as const;

export class AccountsService {
  constructor(private readonly db: PrismaClient) {}

  async list(userId: string): Promise<AccountView[]> {
    const rows = await this.db.account.findMany({
      where: { userId },
      select: VIEW_COLUMNS,
      orderBy: { createdAt: 'asc' },
      take: MAX_ACCOUNTS,
    });
    return Promise.all(rows.map((row) => this.view(row, userId)));
  }

  async create(userId: string, input: CreateAccount): Promise<AccountView> {
    // A burst of simultaneous requests could pass this together; the per-session rate limit
    // bounds how far past the cap that can go.
    if ((await this.db.account.count({ where: { userId } })) >= MAX_ACCOUNTS) {
      throw new AppError('forbidden', 'account_limit');
    }
    const row = {
      id: randomId(),
      userId,
      kind: input.kind,
      name: await this.seal(input.name, 'name', userId),
      currency: input.currency,
      balanceMinor: await this.seal(minorUnits(input.balanceMinor), 'balance_minor', userId),
      balanceAt: new Date(),
    };
    await this.db.account.create({ data: row });
    return {
      id: row.id,
      kind: row.kind,
      name: input.name,
      currency: row.currency,
      balanceMinor: minorUnits(input.balanceMinor),
      balanceAt: row.balanceAt.toISOString(),
    };
  }

  async update(userId: string, input: UpdateAccount): Promise<AccountView> {
    const data: { kind?: AccountKind; name?: string; balanceMinor?: string; balanceAt?: Date } = {};
    if (input.kind !== undefined) data.kind = input.kind;
    if (input.name !== undefined) data.name = await this.seal(input.name, 'name', userId);
    if (input.balanceMinor !== undefined) {
      data.balanceMinor = await this.seal(minorUnits(input.balanceMinor), 'balance_minor', userId);
      data.balanceAt = new Date();
    }
    const { count } = await this.db.account.updateMany({ where: { id: input.id, userId }, data });
    if (count !== 1) throw new AppError('not_found', 'account_not_found');
    const row = await this.db.account.findFirst({ where: { id: input.id, userId }, select: VIEW_COLUMNS });
    if (!row) throw new AppError('not_found', 'account_not_found');
    return this.view(row, userId);
  }

  async remove(userId: string, id: string): Promise<void> {
    const { count } = await this.db.account.deleteMany({ where: { id, userId } });
    if (count !== 1) throw new AppError('not_found', 'account_not_found');
  }

  async seal(value: string, column: 'name' | 'balance_minor', ownerId: string): Promise<string> {
    return encodeEnvelope(await encryptField(value, { table: TABLE, column, ownerId }));
  }

  async open(stored: string, column: 'name' | 'balance_minor', ownerId: string): Promise<string> {
    return decryptField(decodeEnvelope(stored), { table: TABLE, column, ownerId });
  }

  /** The account as the app sees it; fails the request if a field does not decrypt. */
  async view(row: AccountRow, userId: string): Promise<AccountView> {
    const [name, balance] = await Promise.all([
      this.open(row.name, 'name', userId),
      this.open(row.balanceMinor, 'balance_minor', userId),
    ]);
    if (!MINOR_UNITS.test(balance)) throw new AppError('internal_error', 'stored_balance_invalid');
    return { id: row.id, kind: row.kind, name, currency: row.currency, balanceMinor: balance, balanceAt: row.balanceAt.toISOString() };
  }
}
