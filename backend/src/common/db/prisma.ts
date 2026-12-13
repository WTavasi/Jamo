import { PrismaPg } from '@prisma/adapter-pg';
import { PrismaClient } from '../../generated/prisma/client';
import { ConfigError } from '../config/env';
import { readSecret } from '../config/secrets';

// ADR-0008: each service connects as its own least-privilege role, which can reach only its
// own schema. The password comes from a Docker secret, never the environment.

export type ServiceDbRole = 'identity_svc' | 'portfolio_svc' | 'audit_svc' | 'integrations_svc';

const SECRET_FOR: Record<ServiceDbRole, string> = {
  identity_svc: 'identity_db_password',
  portfolio_svc: 'portfolio_db_password',
  audit_svc: 'audit_db_password',
  integrations_svc: 'integrations_db_password',
};

export function createPrisma(role: ServiceDbRole, env: NodeJS.ProcessEnv = process.env): PrismaClient {
  const host = env.DATABASE_HOST;
  if (!host || !/^[0-9.]+$/.test(host)) throw new ConfigError(['DATABASE_HOST']);
  const adapter = new PrismaPg({
    host,
    port: 5432,
    database: env.DATABASE_NAME ?? 'jamo',
    user: role,
    password: readSecret(SECRET_FOR[role]),
    max: 5,
    connectionTimeoutMillis: 3000,
    statement_timeout: 5000,
  });
  return new PrismaClient({ adapter });
}

export type { PrismaClient } from '../../generated/prisma/client';
/** The client handed to an interactive `$transaction` callback. */
export type { TransactionClient } from '../../generated/prisma/internal/prismaNamespace';
/** Generated query and filter types (e.g. `Prisma.TransactionWhereInput`). */
export type { Prisma } from '../../generated/prisma/client';
