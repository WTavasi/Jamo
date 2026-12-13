import { Body, Controller, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import { parseBody as parse } from '../../common/contracts/parse';
import * as contract from '../../common/contracts/transactions';
import { ServiceCall } from '../../security/policy/service-call.decorator';
import { callerUserId as userId } from './caller';
import { TransactionsService } from './transactions.service';

/**
 * Portfolio's internal transaction API (threat model phase-2-transactions). Only the gateway
 * may call it, each route for one operation; the user comes only from the service token.
 */
@Controller('internal/transactions')
export class TransactionsController {
  constructor(@Inject(TransactionsService) private readonly transactions: TransactionsService) {}

  @Post('list')
  @HttpCode(200)
  @ServiceCall('gateway', 'transactions.list')
  list(@Req() req: Request, @Body() body: unknown): Promise<contract.TransactionPage> {
    return this.transactions.list(userId(req), parse(contract.listTransactions, body));
  }

  @Post()
  @ServiceCall('gateway', 'transactions.create')
  create(@Req() req: Request, @Body() body: unknown): Promise<contract.TransactionChange> {
    return this.transactions.create(userId(req), parse(contract.createTransaction, body));
  }

  @Post('update')
  @HttpCode(200)
  @ServiceCall('gateway', 'transactions.update')
  update(@Req() req: Request, @Body() body: unknown): Promise<contract.TransactionChange> {
    return this.transactions.update(userId(req), parse(contract.updateTransaction, body));
  }

  @Post('remove')
  @HttpCode(200)
  @ServiceCall('gateway', 'transactions.remove')
  remove(@Req() req: Request, @Body() body: unknown): Promise<contract.TransactionRemoval> {
    return this.transactions.remove(userId(req), parse(contract.removeTransaction, body).id);
  }
}
