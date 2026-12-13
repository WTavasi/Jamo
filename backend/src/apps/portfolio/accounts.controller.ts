import { Body, Controller, Get, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import * as contract from '../../common/contracts/accounts';
import { parseBody as parse } from '../../common/contracts/parse';
import { ServiceCall } from '../../security/policy/service-call.decorator';
import { AccountsService } from './accounts.service';
import { callerUserId as userId } from './caller';

/**
 * Portfolio's internal account API. Only the gateway may call it, each route for one
 * operation; the gateway has already checked the device signature and resolved the session.
 */
@Controller('internal/accounts')
export class AccountsController {
  constructor(@Inject(AccountsService) private readonly accounts: AccountsService) {}

  @Get()
  @ServiceCall('gateway', 'accounts.list')
  async list(@Req() req: Request): Promise<contract.AccountList> {
    return { accounts: await this.accounts.list(userId(req)) };
  }

  @Post()
  @ServiceCall('gateway', 'accounts.create')
  create(@Req() req: Request, @Body() body: unknown): Promise<contract.AccountView> {
    return this.accounts.create(userId(req), parse(contract.createAccount, body));
  }

  @Post('update')
  @HttpCode(200)
  @ServiceCall('gateway', 'accounts.update')
  update(@Req() req: Request, @Body() body: unknown): Promise<contract.AccountView> {
    return this.accounts.update(userId(req), parse(contract.updateAccount, body));
  }

  @Post('remove')
  @HttpCode(204)
  @ServiceCall('gateway', 'accounts.remove')
  async remove(@Req() req: Request, @Body() body: unknown): Promise<void> {
    await this.accounts.remove(userId(req), parse(contract.removeAccount, body).id);
  }
}
