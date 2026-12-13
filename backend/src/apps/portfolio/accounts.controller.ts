import { Body, Controller, Get, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import { z } from 'zod';
import * as contract from '../../common/contracts/accounts';
import { AppError } from '../../common/errors/app-error';
import { serviceClaims, ServiceCall } from '../../security/policy/service-call.decorator';
import { AccountsService } from './accounts.service';

function parse<T extends z.ZodType>(schema: T, body: unknown): z.infer<T> {
  const result = schema.safeParse(body);
  if (!result.success) throw new AppError('validation_failed', 'body_invalid');
  return result.data;
}

const userIdSchema = z.uuid();

/** The signed-in user the gateway resolved the session to (ADR-0008); never from the body. */
function userId(req: Request): string {
  const sub = userIdSchema.safeParse(serviceClaims(req).sub);
  if (!sub.success) throw new AppError('unauthenticated', 'service_token_without_user');
  return sub.data;
}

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
