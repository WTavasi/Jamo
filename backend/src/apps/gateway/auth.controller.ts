import { Body, Controller, Get, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import type { z } from 'zod';
import * as contract from '../../common/contracts/auth';
import { AppError } from '../../common/errors/app-error';
import type { InternalClient } from '../../common/internal-http/internal-client';
import { DeviceSigned } from '../../security/policy/device-signed.decorator';
import { DeviceSignatureGuard, IDENTITY_CLIENT, verified } from './device-signature.guard';

function parse<T extends z.ZodType>(schema: T, body: unknown): z.infer<T> {
  const result = schema.safeParse(body);
  if (!result.success) throw new AppError('validation_failed', 'body_invalid');
  return result.data;
}

/**
 * The app's sign-up, sign-in and recovery API (DESIGN.md §5). Every route is signed by the device key
 * (ADR-0004); bodies are validated here and again by identity. Responses carry no-store.
 */
@Controller('v1')
export class AuthController {
  constructor(@Inject(IDENTITY_CLIENT) private readonly identity: InternalClient) {}

  /** For session routes: identity re-reads the session from the token (ADR-0004). */
  private forSession<T>(req: Request, method: 'GET' | 'POST', path: string, op: string, body?: unknown): Promise<T> {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    return this.identity.call<T>(method, path, op, {
      ...(body === undefined ? {} : { body }),
      userId: session.userId,
      headers: { 'x-session-token': session.token },
    });
  }

  private forDevice<T>(req: Request, path: string, op: string, body: unknown): Promise<T> {
    return this.identity.call<T>('POST', path, op, { body, headers: { 'x-device-key': verified(req).deviceKey } });
  }

  @Post('signup/start')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  start(@Req() req: Request, @Body() body: unknown): Promise<contract.SignupStarted> {
    return this.forDevice(req, '/internal/signup/start', 'signup.start', parse(contract.signupStart, body));
  }

  @Post('signup/verify-email')
  @HttpCode(204)
  @DeviceSigned('device-key', DeviceSignatureGuard)
  async verifyEmail(@Req() req: Request, @Body() body: unknown): Promise<void> {
    await this.forDevice(req, '/internal/signup/verify-email', 'signup.verify-email', parse(contract.signupVerifyEmail, body));
  }

  @Post('signup/password')
  @HttpCode(204)
  @DeviceSigned('device-key', DeviceSignatureGuard)
  async password(@Req() req: Request, @Body() body: unknown): Promise<void> {
    await this.forDevice(req, '/internal/signup/password', 'signup.password', parse(contract.signupPassword, body));
  }

  @Post('signup/totp')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  totp(@Req() req: Request, @Body() body: unknown): Promise<contract.TotpSetup> {
    return this.forDevice(req, '/internal/signup/totp', 'signup.totp', parse(contract.signupTotp, body));
  }

  @Post('signup/complete')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  complete(@Req() req: Request, @Body() body: unknown): Promise<contract.SignupCompleted> {
    return this.forDevice(req, '/internal/signup/complete', 'signup.complete', parse(contract.signupComplete, body));
  }

  @Post('sign-in')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  signIn(@Req() req: Request, @Body() body: unknown): Promise<contract.SignedIn> {
    return this.forDevice(req, '/internal/sign-in', 'auth.sign-in', parse(contract.signIn, body));
  }

  // DESIGN.md §5.5 and ADR-0027: recovery, signed with the new device's key.

  @Post('recover/code/start')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  recoverCodeStart(@Req() req: Request, @Body() body: unknown): Promise<contract.CodeRecoveryStarted> {
    return this.forDevice(req, '/internal/recover/code/start', 'recover.code-start', parse(contract.recoverCodeStart, body));
  }

  @Post('recover/code/complete')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  recoverCodeComplete(@Req() req: Request, @Body() body: unknown): Promise<contract.SignedIn> {
    return this.forDevice(req, '/internal/recover/code/complete', 'recover.code-complete', parse(contract.recoverCodeComplete, body));
  }

  @Post('recover/email/start')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  recoverEmailStart(@Req() req: Request, @Body() body: unknown): Promise<contract.RecoveryStarted> {
    return this.forDevice(req, '/internal/recover/email/start', 'recover.email-start', parse(contract.recoverEmailStart, body));
  }

  @Post('recover/email/verify')
  @HttpCode(204)
  @DeviceSigned('device-key', DeviceSignatureGuard)
  async recoverEmailVerify(@Req() req: Request, @Body() body: unknown): Promise<void> {
    await this.forDevice(req, '/internal/recover/email/verify', 'recover.email-verify', parse(contract.recoverEmailVerify, body));
  }

  @Post('recover/email/complete')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  recoverEmailComplete(@Req() req: Request, @Body() body: unknown): Promise<contract.SignedIn> {
    return this.forDevice(req, '/internal/recover/email/complete', 'recover.email-complete', parse(contract.recoverEmailComplete, body));
  }

  // ADR-0028: approval from another device.

  @Post('recover/device/start')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  recoverDeviceStart(@Req() req: Request, @Body() body: unknown): Promise<contract.DeviceRecoveryStarted> {
    return this.forDevice(req, '/internal/recover/device/start', 'recover.device-start', parse(contract.recoverDeviceStart, body));
  }

  @Post('recover/device/complete')
  @DeviceSigned('device-key', DeviceSignatureGuard)
  recoverDeviceComplete(@Req() req: Request, @Body() body: unknown): Promise<contract.DeviceRecoveryStatus> {
    return this.forDevice(
      req,
      '/internal/recover/device/complete',
      'recover.device-complete',
      parse(contract.recoverDeviceComplete, body),
    );
  }

  @Post('approvals/approve')
  @HttpCode(204)
  @DeviceSigned('session', DeviceSignatureGuard)
  async approveDevice(@Req() req: Request, @Body() body: unknown): Promise<void> {
    await this.forSession(req, 'POST', '/internal/approvals/approve', 'approvals.approve', parse(contract.approveDevice, body));
  }

  @Post('approvals/decline')
  @HttpCode(204)
  @DeviceSigned('session', DeviceSignatureGuard)
  async declineDevice(@Req() req: Request): Promise<void> {
    await this.forSession(req, 'POST', '/internal/approvals/decline', 'approvals.decline');
  }

  @Post('sign-out')
  @HttpCode(204)
  @DeviceSigned('session', DeviceSignatureGuard)
  async signOut(@Req() req: Request): Promise<void> {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    await this.identity.call('POST', '/internal/sign-out', 'auth.sign-out', {
      userId: session.userId,
      headers: { 'x-session-token': session.token },
    });
  }

  @Post('step-up')
  @DeviceSigned('session', DeviceSignatureGuard)
  stepUp(@Req() req: Request, @Body() body: unknown): Promise<contract.SignedIn> {
    return this.forSession(req, 'POST', '/internal/step-up', 'auth.step-up', parse(contract.stepUp, body));
  }

  @Get('security')
  @DeviceSigned('session', DeviceSignatureGuard)
  security(@Req() req: Request): Promise<contract.SecurityOverview> {
    return this.forSession(req, 'GET', '/internal/security', 'security.read');
  }

  @Post('devices/remove')
  @HttpCode(204)
  @DeviceSigned('session', DeviceSignatureGuard)
  async removeDevice(@Req() req: Request, @Body() body: unknown): Promise<void> {
    await this.forSession(req, 'POST', '/internal/devices/remove', 'devices.remove', parse(contract.removeDevice, body));
  }

  @Post('recovery-codes')
  @DeviceSigned('session', DeviceSignatureGuard)
  recoveryCodes(@Req() req: Request): Promise<contract.RecoveryCodes> {
    return this.forSession(req, 'POST', '/internal/recovery-codes', 'recovery-codes.regenerate');
  }

  @Get('me')
  @DeviceSigned('session', DeviceSignatureGuard)
  me(@Req() req: Request): Promise<contract.Profile> {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    return this.identity.call('GET', '/internal/me', 'profile.read', { userId: session.userId });
  }

  /** Phase 2: the display currency, changeable at any time (threat model phase-2-display-currency). */
  @Post('me/display-currency')
  @HttpCode(200)
  @DeviceSigned('session', DeviceSignatureGuard)
  async setDisplayCurrency(@Req() req: Request, @Body() body: unknown): Promise<contract.Profile> {
    const session = verified(req).session;
    if (!session) throw new AppError('unauthenticated', 'no_session');
    const input = parse(contract.setDisplayCurrency, body);
    return this.identity.call('POST', '/internal/me/display-currency', 'profile.display-currency', { userId: session.userId, body: input });
  }
}
