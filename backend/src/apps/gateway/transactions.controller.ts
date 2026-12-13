import { Body, Controller, Header, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import { parseBody as parse } from '../../common/contracts/parse';
import * as contract from '../../common/contracts/transactions';
import { AppError } from '../../common/errors/app-error';
import type { InternalClient } from '../../common/internal-http/internal-client';
import { DeviceSigned } from '../../security/policy/device-signed.decorator';
import { PORTFOLIO_CLIENT } from './accounts.controller';
import { DeviceSignatureGuard, verified } from './device-signature.guard';

/**
 * Manual transactions (threat model phase-2-transactions). Device-signed with a session
 * (ADR-0004); the user comes from the session and reaches portfolio only in the service
 * token. Bodies are validated here and again by portfolio. Financial data: no-store.
 */
@Controller('v1/transactions')
export class TransactionsController {
  constructor(@Inject(PORTFOLIO_CLIENT) private readonly portfolio: InternalClient) {}

  private user(req: Request): string {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    return session.userId;
  }

  @Post('list')
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async list(@Req() req: Request, @Body() body: unknown): Promise<contract.TransactionPage> {
    const input = parse(contract.listTransactions, body);
    return this.portfolio.call('POST', '/internal/transactions/list', 'transactions.list', { userId: this.user(req), body: input });
  }

  @Post()
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async create(@Req() req: Request, @Body() body: unknown): Promise<contract.TransactionChange> {
    const input = parse(contract.createTransaction, body);
    return this.portfolio.call('POST', '/internal/transactions', 'transactions.create', { userId: this.user(req), body: input });
  }

  @Post('update')
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async update(@Req() req: Request, @Body() body: unknown): Promise<contract.TransactionChange> {
    const input = parse(contract.updateTransaction, body);
    return this.portfolio.call('POST', '/internal/transactions/update', 'transactions.update', { userId: this.user(req), body: input });
  }

  @Post('remove')
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async remove(@Req() req: Request, @Body() body: unknown): Promise<contract.TransactionRemoval> {
    const input = parse(contract.removeTransaction, body);
    return this.portfolio.call('POST', '/internal/transactions/remove', 'transactions.remove', { userId: this.user(req), body: input });
  }
}
