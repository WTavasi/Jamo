import { Controller, Get, Header, Inject, Req } from '@nestjs/common';
import type { Request } from 'express';
import type { FxRates } from '../../common/contracts/fx';
import { AppError } from '../../common/errors/app-error';
import type { InternalClient } from '../../common/internal-http/internal-client';
import { DeviceSigned } from '../../security/policy/device-signed.decorator';
import { PORTFOLIO_CLIENT } from './accounts.controller';
import { DeviceSignatureGuard, verified } from './device-signature.guard';

/** Exchange rates (threat model phase-2-display-currency): device-signed, with a session. */
@Controller('v1/fx')
export class FxController {
  constructor(@Inject(PORTFOLIO_CLIENT) private readonly portfolio: InternalClient) {}

  @Get()
  @Header('Cache-Control', 'no-store')
  @DeviceSigned('session', DeviceSignatureGuard)
  async list(@Req() req: Request): Promise<FxRates> {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    return this.portfolio.call('GET', '/internal/fx', 'fx.list', { userId: session.userId });
  }
}
