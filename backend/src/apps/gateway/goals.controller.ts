import { Body, Controller, Get, Header, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import * as contract from '../../common/contracts/goals';
import { parseBody as parse } from '../../common/contracts/parse';
import { AppError } from '../../common/errors/app-error';
import type { InternalClient } from '../../common/internal-http/internal-client';
import { DeviceSigned } from '../../security/policy/device-signed.decorator';
import { PORTFOLIO_CLIENT } from './accounts.controller';
import { DeviceSignatureGuard, verified } from './device-signature.guard';

/**
 * Goals (threat model phase-2-goals). Device-signed with a session (ADR-0004); the user comes
 * from the session and reaches portfolio only in the service token. Financial data: no-store.
 */
@Controller('v1/goals')
export class GoalsController {
  constructor(@Inject(PORTFOLIO_CLIENT) private readonly portfolio: InternalClient) {}

  private user(req: Request): string {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    return session.userId;
  }

  @Get()
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async list(@Req() req: Request): Promise<contract.GoalList> {
    return this.portfolio.call('GET', '/internal/goals', 'goals.list', { userId: this.user(req) });
  }

  @Post()
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async create(@Req() req: Request, @Body() body: unknown): Promise<contract.GoalView> {
    const input = parse(contract.createGoal, body);
    return this.portfolio.call('POST', '/internal/goals', 'goals.create', { userId: this.user(req), body: input });
  }

  @Post('update')
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async update(@Req() req: Request, @Body() body: unknown): Promise<contract.GoalView> {
    const input = parse(contract.updateGoal, body);
    return this.portfolio.call('POST', '/internal/goals/update', 'goals.update', { userId: this.user(req), body: input });
  }

  @Post('remove')
  @HttpCode(204)
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async remove(@Req() req: Request, @Body() body: unknown): Promise<void> {
    const input = parse(contract.removeGoal, body);
    await this.portfolio.call('POST', '/internal/goals/remove', 'goals.remove', { userId: this.user(req), body: input });
  }
}
