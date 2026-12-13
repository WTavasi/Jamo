import { Inject, Module, type OnApplicationShutdown } from '@nestjs/common';
import { createPrisma, type PrismaClient } from '../../common/db/prisma';
import { HealthModule } from '../../common/health/health.controller';
import { AccountsController } from './accounts.controller';
import { AccountsService } from './accounts.service';
import { FxController } from './fx.controller';
import { FxService } from './fx.service';
import { GoalsController } from './goals.controller';
import { GoalsService } from './goals.service';
import { TransactionsController } from './transactions.controller';
import { TransactionsService } from './transactions.service';

const PRISMA = Symbol('PRISMA');

class Connections implements OnApplicationShutdown {
  constructor(@Inject(PRISMA) private readonly db: PrismaClient) {}

  async onApplicationShutdown(): Promise<void> {
    await this.db.$disconnect();
  }
}

/**
 * Z2 Core – portfolio: accounts, transactions, goals and FX rates now; holdings later (ADR-0008).
 * Reachable only by the gateway, with service tokens; health is public. Its database role
 * reaches only the portfolio schema; its Vault role may only unwrap owner data keys (ADR-0024).
 */
@Module({
  imports: [HealthModule],
  controllers: [AccountsController, TransactionsController, GoalsController, FxController],
  providers: [
    { provide: PRISMA, useFactory: () => createPrisma('portfolio_svc') },
    { provide: AccountsService, inject: [PRISMA], useFactory: (db: PrismaClient) => new AccountsService(db) },
    {
      provide: TransactionsService,
      inject: [PRISMA, AccountsService],
      useFactory: (db: PrismaClient, accounts: AccountsService) => new TransactionsService(db, accounts),
    },
    { provide: FxService, inject: [PRISMA], useFactory: (db: PrismaClient) => new FxService(db) },
    { provide: GoalsService, inject: [PRISMA], useFactory: (db: PrismaClient) => new GoalsService(db) },
    Connections,
  ],
})
export class PortfolioModule {}
