import { Body, Controller, Get, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import * as contract from '../../common/contracts/goals';
import { parseBody as parse } from '../../common/contracts/parse';
import { ServiceCall } from '../../security/policy/service-call.decorator';
import { callerUserId as userId } from './caller';
import { GoalsService } from './goals.service';

/** Portfolio's internal goal API: the gateway only, one operation per route (threat model phase-2-goals). */
@Controller('internal/goals')
export class GoalsController {
  constructor(@Inject(GoalsService) private readonly goals: GoalsService) {}

  @Get()
  @ServiceCall('gateway', 'goals.list')
  async list(@Req() req: Request): Promise<contract.GoalList> {
    return { goals: await this.goals.list(userId(req)) };
  }

  @Post()
  @ServiceCall('gateway', 'goals.create')
  create(@Req() req: Request, @Body() body: unknown): Promise<contract.GoalView> {
    return this.goals.create(userId(req), parse(contract.createGoal, body));
  }

  @Post('update')
  @HttpCode(200)
  @ServiceCall('gateway', 'goals.update')
  update(@Req() req: Request, @Body() body: unknown): Promise<contract.GoalView> {
    return this.goals.update(userId(req), parse(contract.updateGoal, body));
  }

  @Post('remove')
  @HttpCode(204)
  @ServiceCall('gateway', 'goals.remove')
  async remove(@Req() req: Request, @Body() body: unknown): Promise<void> {
    await this.goals.remove(userId(req), parse(contract.removeGoal, body).id);
  }
}
