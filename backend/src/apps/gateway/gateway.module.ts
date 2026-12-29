import { Inject, Module, type OnApplicationShutdown, type OnModuleInit } from '@nestjs/common';
import { HealthModule } from '../../common/health/health.controller';
import { InternalClient } from '../../common/internal-http/internal-client';
import { createRedis, type Redis } from '../../common/redis/redis';
import { AccountsController, PORTFOLIO_CLIENT } from './accounts.controller';
import { ExportController } from './export.controller';
import { FxController } from './fx.controller';
import { GoalsController } from './goals.controller';
import { TransactionsController } from './transactions.controller';
import { AuthController } from './auth.controller';
import { DeviceSignatureGuard, IDENTITY_CLIENT } from './device-signature.guard';
import { EdgeStore } from './edge-store';

const EDGE_REDIS = Symbol('EDGE_REDIS');

function required(name: string): string {
  const value = process.env[name];
  if (!value) throw new Error(`${name} is not set`);
  return value;
}

class EdgeConnection implements OnModuleInit, OnApplicationShutdown {
  constructor(@Inject(EDGE_REDIS) private readonly redis: Redis) {}

  async onModuleInit(): Promise<void> {
    await this.redis.connect();
  }

  async onApplicationShutdown(): Promise<void> {
    await this.redis.close();
  }
}

/**
 * Z1 Edge – gateway (BFF): request signatures, nonces, rate limits and schema validation,
 * then forwards to identity and portfolio with service tokens (ADR-0004, ADR-0008, ADR-0020). It holds no
 * user data and reaches no data store except edge-redis.
 */
@Module({
  imports: [HealthModule],
  controllers: [AuthController, AccountsController, TransactionsController, GoalsController, FxController, ExportController],
  providers: [
    {
      provide: EDGE_REDIS,
      useFactory: () =>
        createRedis({ host: required('EDGE_REDIS_HOST'), username: 'gateway', passwordSecret: 'edge_redis_gateway_password' }),
    },
    { provide: EdgeStore, inject: [EDGE_REDIS], useFactory: (redis: Redis) => new EdgeStore(redis) },
    { provide: IDENTITY_CLIENT, useFactory: () => new InternalClient(required('IDENTITY_URL'), 'identity') },
    { provide: PORTFOLIO_CLIENT, useFactory: () => new InternalClient(required('PORTFOLIO_URL'), 'portfolio') },
    DeviceSignatureGuard,
    EdgeConnection,
  ],
})
export class GatewayModule {}
