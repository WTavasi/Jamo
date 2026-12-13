import { Controller, Get, Inject, Req } from '@nestjs/common';
import type { Request } from 'express';
import type { FxRates } from '../../common/contracts/fx';
import { ServiceCall } from '../../security/policy/service-call.decorator';
import { callerUserId } from './caller';
import { FxService } from './fx.service';

/** Exchange rates for the gateway, for signed-in users only (threat model phase-2-display-currency). */
@Controller('internal/fx')
export class FxController {
  constructor(@Inject(FxService) private readonly fx: FxService) {}

  @Get()
  @ServiceCall('gateway', 'fx.list')
  list(@Req() req: Request): Promise<FxRates> {
    callerUserId(req);
    return this.fx.list();
  }
}
