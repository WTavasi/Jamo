import { MINOR_UNITS } from '../../common/contracts/accounts';
import type { CreateGoal, GoalView, UpdateGoal } from '../../common/contracts/goals';
import { MAX_GOALS } from '../../common/contracts/goals';
import type { Prisma, PrismaClient } from '../../common/db/prisma';
import { AppError } from '../../common/errors/app-error';
import { decodeEnvelope, decryptField, encodeEnvelope, encryptField, randomId } from '../../security/crypto';

// docs/security/threat-models/phase-2-goals.md. Every query carries the owner in its WHERE. A
// link is checked here (the account must be the caller's and in the goal's currency) and again
// by the database, whose foreign key names the account and its owner together.

const TABLE = 'goals';
type Column = 'name' | 'target_minor' | 'saved_minor';

const COLUMNS = {
  id: true,
  name: true,
  targetMinor: true,
  savedMinor: true,
  currency: true,
  linkedAccountId: true,
  dueDate: true,
} as const;

interface GoalRow {
  readonly id: string;
  readonly name: string;
  readonly targetMinor: string;
  readonly savedMinor: string;
  readonly currency: string;
  readonly linkedAccountId: string | null;
  readonly dueDate: Date | null;
}

const canonical = (value: string): string => BigInt(value).toString();
const asDate = (value: string): Date => new Date(`${value}T00:00:00.000Z`);

export class GoalsService {
  constructor(private readonly db: PrismaClient) {}

  async list(userId: string): Promise<GoalView[]> {
    const rows = await this.db.goal.findMany({ where: { userId }, select: COLUMNS, orderBy: { createdAt: 'asc' }, take: MAX_GOALS });
    return Promise.all(rows.map((row) => this.view(row, userId)));
  }

  async create(userId: string, input: CreateGoal): Promise<GoalView> {
    if ((await this.db.goal.count({ where: { userId } })) >= MAX_GOALS) throw new AppError('forbidden', 'goal_limit');
    if (input.linkedAccountId !== undefined) await this.checkLink(userId, input.linkedAccountId, input.currency);
    const id = randomId();
    await this.db.goal.create({
      data: {
        id,
        userId,
        name: await this.seal(input.name, 'name', userId),
        targetMinor: await this.seal(canonical(input.targetMinor), 'target_minor', userId),
        savedMinor: await this.seal(canonical(input.savedMinor ?? '0'), 'saved_minor', userId),
        currency: input.currency,
        linkedAccountId: input.linkedAccountId ?? null,
        dueDate: input.dueDate === undefined ? null : asDate(input.dueDate),
      },
    });
    return {
      id,
      name: input.name,
      targetMinor: canonical(input.targetMinor),
      savedMinor: canonical(input.savedMinor ?? '0'),
      currency: input.currency,
      linkedAccountId: input.linkedAccountId ?? null,
      dueDate: input.dueDate ?? null,
    };
  }

  async update(userId: string, input: UpdateGoal): Promise<GoalView> {
    const current = await this.db.goal.findFirst({ where: { id: input.id, userId }, select: { currency: true } });
    if (!current) throw new AppError('not_found', 'goal_not_found');
    if (typeof input.linkedAccountId === 'string') await this.checkLink(userId, input.linkedAccountId, current.currency);

    const data: Prisma.GoalUpdateManyMutationInput & { linkedAccountId?: string | null } = {};
    if (input.name !== undefined) data.name = await this.seal(input.name, 'name', userId);
    if (input.targetMinor !== undefined) data.targetMinor = await this.seal(canonical(input.targetMinor), 'target_minor', userId);
    if (input.savedMinor !== undefined) data.savedMinor = await this.seal(canonical(input.savedMinor), 'saved_minor', userId);
    if (input.linkedAccountId !== undefined) data.linkedAccountId = input.linkedAccountId;
    if (input.dueDate !== undefined) data.dueDate = input.dueDate === null ? null : asDate(input.dueDate);

    const { count } = await this.db.goal.updateMany({ where: { id: input.id, userId }, data });
    if (count !== 1) throw new AppError('not_found', 'goal_not_found');
    const row = await this.db.goal.findFirst({ where: { id: input.id, userId }, select: COLUMNS });
    if (!row) throw new AppError('not_found', 'goal_not_found');
    return this.view(row, userId);
  }

  async remove(userId: string, id: string): Promise<void> {
    const { count } = await this.db.goal.deleteMany({ where: { id, userId } });
    if (count !== 1) throw new AppError('not_found', 'goal_not_found');
  }

  /** The account must be the caller's (else not_found, as if it did not exist) and in the goal's currency. */
  private async checkLink(userId: string, accountId: string, currency: string): Promise<void> {
    const account = await this.db.account.findFirst({ where: { id: accountId, userId }, select: { currency: true } });
    if (!account) throw new AppError('not_found', 'account_not_found');
    if (account.currency !== currency) throw new AppError('validation_failed', 'currency_mismatch');
  }

  private async seal(value: string, column: Column, ownerId: string): Promise<string> {
    return encodeEnvelope(await encryptField(value, { table: TABLE, column, ownerId }));
  }

  private async open(stored: string, column: Column, ownerId: string): Promise<string> {
    return decryptField(decodeEnvelope(stored), { table: TABLE, column, ownerId });
  }

  private async view(row: GoalRow, userId: string): Promise<GoalView> {
    const [name, targetMinor, savedMinor] = await Promise.all([
      this.open(row.name, 'name', userId),
      this.open(row.targetMinor, 'target_minor', userId),
      this.open(row.savedMinor, 'saved_minor', userId),
    ]);
    if (!MINOR_UNITS.test(targetMinor) || !MINOR_UNITS.test(savedMinor)) throw new AppError('internal_error', 'stored_amount_invalid');
    return {
      id: row.id,
      name,
      targetMinor,
      savedMinor,
      currency: row.currency,
      linkedAccountId: row.linkedAccountId,
      dueDate: row.dueDate === null ? null : row.dueDate.toISOString().slice(0, 10),
    };
  }
}
