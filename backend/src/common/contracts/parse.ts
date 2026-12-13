import type { z } from 'zod';
import { AppError } from '../errors/app-error';

/** Validates a request body against a contract; anything else is `validation_failed` (ADR-0010). */
export function parseBody<T extends z.ZodType>(schema: T, body: unknown): z.infer<T> {
  const result = schema.safeParse(body);
  if (!result.success) throw new AppError('validation_failed', 'body_invalid');
  return result.data;
}
