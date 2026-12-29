import { Body, Controller, Get, Headers, HttpCode, Inject, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import type { z } from 'zod';
import * as contract from '../../common/contracts/auth';
import type { ExportedIdentity } from '../../common/contracts/export';
import { AppError } from '../../common/errors/app-error';
import { serviceClaims, ServiceCall } from '../../security/policy/service-call.decorator';
import { AuthService } from './auth.service';

function parse<T extends z.ZodType>(schema: T, body: unknown): z.infer<T> {
  const result = schema.safeParse(body);
  if (!result.success) throw new AppError('validation_failed', 'body_invalid');
  return result.data;
}

/** The device key the gateway verified the request signature with (ADR-0004). */
function deviceKey(header: unknown): string {
  return parse(contract.devicePublicKey, header);
}

/** The signed-in user the gateway resolved the session to; never from the client. */
function userId(req: Request): string {
  const sub = serviceClaims(req).sub;
  if (!sub) throw new AppError('unauthenticated', 'service_token_without_user');
  return sub;
}

const sessionToken = (header: unknown) => {
  if (typeof header !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(header)) throw new AppError('unauthenticated', 'session_token_missing');
  return header;
};

/**
 * Identity's internal API. Only the gateway may call it, each route for one operation
 * (ADR-0008); the gateway has already checked the device signature and nonce.
 */
@Controller('internal')
export class AuthController {
  constructor(@Inject(AuthService) private readonly auth: AuthService) {}

  @Post('signup/start')
  @ServiceCall('gateway', 'signup.start')
  start(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.SignupStarted> {
    return this.auth.startSignup(parse(contract.signupStart, body), deviceKey(key));
  }

  @Post('signup/verify-email')
  @HttpCode(204)
  @ServiceCall('gateway', 'signup.verify-email')
  async verifyEmail(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<void> {
    const input = parse(contract.signupVerifyEmail, body);
    await this.auth.verifySignupEmail(input.signupId, input.code, deviceKey(key));
  }

  @Post('signup/password')
  @HttpCode(204)
  @ServiceCall('gateway', 'signup.password')
  async password(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<void> {
    const input = parse(contract.signupPassword, body);
    await this.auth.setSignupPassword(input.signupId, input.password, deviceKey(key));
  }

  @Post('signup/totp')
  @ServiceCall('gateway', 'signup.totp')
  totp(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.TotpSetup> {
    return this.auth.startSignupTotp(parse(contract.signupTotp, body).signupId, deviceKey(key));
  }

  @Post('signup/complete')
  @ServiceCall('gateway', 'signup.complete')
  complete(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.SignupCompleted> {
    const input = parse(contract.signupComplete, body);
    return this.auth.completeSignup(input.signupId, input.totpCode, input.deviceName, deviceKey(key));
  }

  @Post('sign-in')
  @ServiceCall('gateway', 'auth.sign-in')
  signIn(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.SignedIn> {
    return this.auth.signIn(parse(contract.signIn, body), deviceKey(key));
  }

  // DESIGN.md §5.5 and ADR-0027: recovery. No session; signed with the new device's key.

  @Post('recover/code/start')
  @ServiceCall('gateway', 'recover.code-start')
  recoverCodeStart(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.CodeRecoveryStarted> {
    return this.auth.startCodeRecovery(parse(contract.recoverCodeStart, body), deviceKey(key));
  }

  @Post('recover/code/complete')
  @ServiceCall('gateway', 'recover.code-complete')
  recoverCodeComplete(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.SignedIn> {
    const input = parse(contract.recoverCodeComplete, body);
    return this.auth.completeCodeRecovery(input.recoveryId, input.totpCode, input.deviceName, deviceKey(key));
  }

  @Post('recover/email/start')
  @ServiceCall('gateway', 'recover.email-start')
  recoverEmailStart(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.RecoveryStarted> {
    return this.auth.startEmailRecovery(parse(contract.recoverEmailStart, body).email, deviceKey(key));
  }

  @Post('recover/email/verify')
  @HttpCode(204)
  @ServiceCall('gateway', 'recover.email-verify')
  async recoverEmailVerify(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<void> {
    const input = parse(contract.recoverEmailVerify, body);
    await this.auth.verifyEmailRecovery(input.recoveryId, input.code, input.totpCode, deviceKey(key));
  }

  @Post('recover/email/complete')
  @ServiceCall('gateway', 'recover.email-complete')
  recoverEmailComplete(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.SignedIn> {
    const input = parse(contract.recoverEmailComplete, body);
    return this.auth.completeEmailRecovery(input.recoveryId, input.password, input.deviceName, deviceKey(key));
  }

  // ADR-0028: approval from another device. The new device signs with its key; the approving
  // device uses its session.

  @Post('recover/device/start')
  @ServiceCall('gateway', 'recover.device-start')
  recoverDeviceStart(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.DeviceRecoveryStarted> {
    return this.auth.startDeviceRecovery(parse(contract.recoverDeviceStart, body), deviceKey(key));
  }

  @Post('recover/device/complete')
  @ServiceCall('gateway', 'recover.device-complete')
  recoverDeviceComplete(@Body() body: unknown, @Headers('x-device-key') key: unknown): Promise<contract.DeviceRecoveryStatus> {
    return this.auth.completeDeviceRecovery(parse(contract.recoverDeviceComplete, body).recoveryId, deviceKey(key));
  }

  @Post('approvals/approve')
  @HttpCode(204)
  @ServiceCall('gateway', 'approvals.approve')
  async approveDevice(@Req() req: Request, @Body() body: unknown, @Headers('x-session-token') token: unknown): Promise<void> {
    await this.auth.approveDevice(userId(req), sessionToken(token), parse(contract.approveDevice, body).code);
  }

  @Post('approvals/decline')
  @HttpCode(204)
  @ServiceCall('gateway', 'approvals.decline')
  async declineDevice(@Req() req: Request, @Headers('x-session-token') token: unknown): Promise<void> {
    await this.auth.declineDevice(userId(req), sessionToken(token));
  }

  @Post('sessions/resolve')
  @ServiceCall('gateway', 'sessions.resolve')
  resolve(@Headers('x-session-token') token: unknown): Promise<contract.ResolvedSession> {
    return this.auth.resolveSession(sessionToken(token));
  }

  @Post('sign-out')
  @HttpCode(204)
  @ServiceCall('gateway', 'auth.sign-out')
  async signOut(@Req() req: Request, @Headers('x-session-token') token: unknown): Promise<void> {
    await this.auth.signOut(userId(req), sessionToken(token));
  }

  @Post('step-up')
  @ServiceCall('gateway', 'auth.step-up')
  stepUp(@Req() req: Request, @Body() body: unknown, @Headers('x-session-token') token: unknown): Promise<contract.SignedIn> {
    return this.auth.stepUp(userId(req), sessionToken(token), parse(contract.stepUp, body).totpCode);
  }

  @Get('security')
  @ServiceCall('gateway', 'security.read')
  security(@Req() req: Request, @Headers('x-session-token') token: unknown): Promise<contract.SecurityOverview> {
    return this.auth.security(userId(req), sessionToken(token));
  }

  @Post('devices/remove')
  @HttpCode(204)
  @ServiceCall('gateway', 'devices.remove')
  async removeDevice(@Req() req: Request, @Body() body: unknown, @Headers('x-session-token') token: unknown): Promise<void> {
    await this.auth.removeDevice(userId(req), sessionToken(token), parse(contract.removeDevice, body).deviceId);
  }

  @Post('recovery-codes')
  @ServiceCall('gateway', 'recovery-codes.regenerate')
  recoveryCodes(@Req() req: Request, @Headers('x-session-token') token: unknown): Promise<contract.RecoveryCodes> {
    return this.auth.newRecoveryCodes(userId(req), sessionToken(token));
  }

  /** §6.2 for exports, then what identity holds about the user (threat model phase-2-export-data). */
  @Post('export')
  @HttpCode(200)
  @ServiceCall('gateway', 'export.authorise')
  authoriseExport(@Req() req: Request, @Headers('x-session-token') token: unknown): Promise<ExportedIdentity> {
    return this.auth.authoriseExport(userId(req), sessionToken(token));
  }

  @Get('me')
  @ServiceCall('gateway', 'profile.read')
  me(@Req() req: Request): Promise<contract.Profile> {
    return this.auth.profile(userId(req));
  }

  @Post('me/display-currency')
  @HttpCode(200)
  @ServiceCall('gateway', 'profile.display-currency')
  setDisplayCurrency(@Req() req: Request, @Body() body: unknown): Promise<contract.Profile> {
    return this.auth.setDisplayCurrency(userId(req), parse(contract.setDisplayCurrency, body).displayCurrency);
  }
}
