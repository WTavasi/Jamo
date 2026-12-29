import { Body, Controller, Header, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import type { AccountList } from '../../common/contracts/accounts';
import { type DataExport, EXPORT_PAGE, type ExportedIdentity, exportRequest } from '../../common/contracts/export';
import type { GoalList } from '../../common/contracts/goals';
import { parseBody as parse } from '../../common/contracts/parse';
import { type ListTransactions, MAX_TRANSACTIONS, type TransactionPage, type TransactionView } from '../../common/contracts/transactions';
import { AppError } from '../../common/errors/app-error';
import type { InternalClient } from '../../common/internal-http/internal-client';
import { DeviceSigned } from '../../security/policy/device-signed.decorator';
import { PORTFOLIO_CLIENT } from './accounts.controller';
import { DeviceSignatureGuard, IDENTITY_CLIENT, verified } from './device-signature.guard';

// The cap can be passed slightly by simultaneous adds, so allow twice as many pages.
const MAX_PAGES = (2 * MAX_TRANSACTIONS) / EXPORT_PAGE;

/**
 * Everything Jamo holds about the signed-in user (ADR-0012; threat model phase-2-export-data).
 * Identity applies §6.2 (fresh step-up, settled device, 3 a day) and audits it first; nothing
 * financial is read unless it agrees.
 */
@Controller('v1/export')
export class ExportController {
  constructor(
    @Inject(IDENTITY_CLIENT) private readonly identity: InternalClient,
    @Inject(PORTFOLIO_CLIENT) private readonly portfolio: InternalClient,
  ) {}

  @Post()
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async export(@Req() req: Request, @Body() body: unknown): Promise<DataExport> {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    parse(exportRequest, body);
    const { userId, token } = session;

    const identity = await this.identity.call<ExportedIdentity>('POST', '/internal/export', 'export.authorise', {
      userId,
      headers: { 'x-session-token': token },
    });
    const { accounts } = await this.portfolio.call<AccountList>('GET', '/internal/accounts', 'accounts.list', { userId });
    const { goals } = await this.portfolio.call<GoalList>('GET', '/internal/goals', 'goals.list', { userId });
    return { ...identity, accounts, transactions: await this.allTransactions(userId), goals };
  }

  /** Every page, newest first. A set that does not end fails; it is never cut short. */
  private async allTransactions(userId: string): Promise<TransactionView[]> {
    const all: TransactionView[] = [];
    let before: ListTransactions['before'];
    for (let page = 0; page < MAX_PAGES; page += 1) {
      const body: ListTransactions = { limit: EXPORT_PAGE, ...(before ? { before } : {}) };
      const { transactions, more } = await this.portfolio.call<TransactionPage>(
        'POST',
        '/internal/transactions/list',
        'transactions.list',
        { userId, body },
      );
      all.push(...transactions);
      if (!more) return all;
      const last = transactions.at(-1);
      if (!last) break;
      before = { postedAt: last.postedAt, id: last.id };
    }
    throw new AppError('service_unavailable', 'export_pages_did_not_end');
  }
}
