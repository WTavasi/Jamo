import { Body, Controller, Get, Header, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import type { z } from 'zod';
import * as contract from '../../common/contracts/accounts';
import { AppError } from '../../common/errors/app-error';
import type { InternalClient } from '../../common/internal-http/internal-client';
import { DeviceSigned } from '../../security/policy/device-signed.decorator';
import { DeviceSignatureGuard, verified } from './device-signature.guard';

export const PORTFOLIO_CLIENT = Symbol('PORTFOLIO_CLIENT');

function parse<T extends z.ZodType>(schema: T, body: unknown): z.infer<T> {
  const result = schema.safeParse(body);
  if (!result.success) throw new AppError('validation_failed', 'body_invalid');
  return result.data;
}

/**
 * DESIGN.md §6.2: manual accounts. Signed by the device and tied to a session (ADR-0004); the
 * user comes from the session identity resolved, and goes to portfolio only inside the
 * service token. Bodies are validated here and again by portfolio. Financial data: no-store.
 */
@Controller('v1/accounts')
export class AccountsController {
  constructor(@Inject(PORTFOLIO_CLIENT) private readonly portfolio: InternalClient) {}

  private user(req: Request): string {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    return session.userId;
  }

  @Get()
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async list(@Req() req: Request): Promise<contract.AccountList> {
    return this.portfolio.call('GET', '/internal/accounts', 'accounts.list', { userId: this.user(req) });
  }

  @Post()
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async create(@Req() req: Request, @Body() body: unknown): Promise<contract.AccountView> {
    const input = parse(contract.createAccount, body);
    return this.portfolio.call('POST', '/internal/accounts', 'accounts.create', { userId: this.user(req), body: input });
  }

  @Post('update')
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async update(@Req() req: Request, @Body() body: unknown): Promise<contract.AccountView> {
    const input = parse(contract.updateAccount, body);
    return this.portfolio.call('POST', '/internal/accounts/update', 'accounts.update', { userId: this.user(req), body: input });
  }

  @Post('remove')
  @HttpCode(204)
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async remove(@Req() req: Request, @Body() body: unknown): Promise<void> {
    const input = parse(contract.removeAccount, body);
    await this.portfolio.call('POST', '/internal/accounts/remove', 'accounts.remove', { userId: this.user(req), body: input });
  }
}
