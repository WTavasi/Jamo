import type { Request } from 'express';
import { z } from 'zod';
import { AppError } from '../../common/errors/app-error';
import { serviceClaims } from '../../security/policy/service-call.decorator';

const userIdSchema = z.uuid();

/** The signed-in user the gateway resolved the session to (ADR-0008); never from the body. */
export function callerUserId(req: Request): string {
  const sub = userIdSchema.safeParse(serviceClaims(req).sub);
  if (!sub.success) throw new AppError('unauthenticated', 'service_token_without_user');
  return sub.data;
}
