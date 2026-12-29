#!/usr/bin/env node
// End-to-end check of sign-up, sign-in, manual accounts, step-up, devices and recovery through the running stack (DESIGN.md §5, ADR-0004,
// ADR-0026). Plays the iOS app: a P-256 device key signs every request. Reads the email code
// from Mailpit. Synthetic data only; talks to 127.0.0.1 only. Exits non-zero on any failure.
//
//   node infra/scripts/auth-flow.mjs
import { createHash, createHmac, generateKeyPairSync, randomBytes, randomUUID, sign } from 'node:crypto';

const GATEWAY = 'http://127.0.0.1:8080';
const MAILPIT = 'http://127.0.0.1:8025';

let passed = 0;
let failed = 0;
const ok = (label) => {
  passed += 1;
  console.log(`  ok    ${label}`);
};
const bad = (label) => {
  failed += 1;
  console.log(`  FAIL  ${label}`);
};
const expect = (condition, label) => (condition ? ok(label) : bad(label));

function newDevice() {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  return { privateKey, publicKey: publicKey.export({ format: 'der', type: 'spki' }).toString('base64url') };
}

/** Signs exactly as the app does: JAMO-SIG-V1, method, path, timestamp, nonce, body hash. */
async function call(device, method, path, body, { token, nonce, sendKey = !token, timestamp } = {}) {
  const raw = body === undefined ? '' : JSON.stringify(body);
  const ts = timestamp ?? String(Math.floor(Date.now() / 1000));
  const n = nonce ?? randomBytes(16).toString('base64url');
  const bodyHash = createHash('sha256').update(raw).digest('base64url');
  const input = ['JAMO-SIG-V1', method, path, ts, n, bodyHash].join('\n');
  const signature = sign('sha256', Buffer.from(input), { key: device.privateKey, dsaEncoding: 'der' }).toString('base64url');
  const headers = { 'x-jamo-timestamp': ts, 'x-jamo-nonce': n, 'x-jamo-signature': signature };
  if (raw) headers['content-type'] = 'application/json';
  if (sendKey) headers['x-jamo-device-key'] = device.publicKey;
  if (token) headers.authorization = `Bearer ${token}`;
  const response = await fetch(`${GATEWAY}${path}`, { method, headers, body: raw || undefined });
  const text = await response.text();
  return { status: response.status, body: text ? JSON.parse(text) : null, nonce: n };
}

function totp(secret, offsetSteps = 0) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  let bits = '';
  for (const char of secret) bits += alphabet.indexOf(char).toString(2).padStart(5, '0');
  const key = Buffer.from(bits.match(/.{8}/g).map((b) => parseInt(b, 2)));
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(Math.floor(Date.now() / 30000) + offsetSteps));
  const mac = createHmac('sha1', key).update(counter).digest();
  const offset = mac[mac.length - 1] & 15;
  return String((mac.readUInt32BE(offset) & 0x7fffffff) % 1e6).padStart(6, '0');
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const currentStep = () => Math.floor(Date.now() / 30000);
let lastStep = -1;

/** A code for a step not used yet (codes are single-use); waits for the next step if needed. */
async function freshTotp(secret) {
  for (;;) {
    for (const offset of [0, 1]) {
      if (currentStep() + offset > lastStep) {
        lastStep = currentStep() + offset;
        return totp(secret, offset);
      }
    }
    await sleep(30000 - (Date.now() % 30000) + 500);
  }
}

/** A code no step the server accepts (±1) would match. */
const wrongTotp = (secret) => ['000000', '111111', '222222', '333333'].find((c) => ![-1, 0, 1].some((o) => totp(secret, o) === c));

/** The newest email to `address` with this subject (and containing `text`, if given). */
async function mailFor(address, subject, text) {
  for (let attempt = 0; attempt < 30; attempt += 1) {
    const list = await (await fetch(`${MAILPIT}/api/v1/search?query=${encodeURIComponent(`to:${address}`)}`)).json();
    for (const found of list.messages?.filter((m) => m.Subject === subject) ?? []) {
      const body = (await (await fetch(`${MAILPIT}/api/v1/message/${found.ID}`)).json()).Text;
      if (text === undefined || body?.includes(text)) return body;
    }
    await new Promise((resolve) => setTimeout(resolve, 500));
  }
  return null;
}

const email = `test-${randomUUID()}@example.com`;
let password = `orange tractor ${randomUUID()}`;
const device = newDevice();
const profile = { email, preferredName: 'Amina', country: 'KE', locale: 'en-KE', displayCurrency: 'KES' };

console.log('Sign-up (§5.1)');
const start = await call(device, 'POST', '/v1/signup/start', profile);
expect(start.status === 201 && /^[A-Za-z0-9_-]{43}$/.test(start.body?.signupId ?? ''), 'start returns a sign-up id');
const signupId = start.body?.signupId;
const codeMail = await mailFor(email, 'Your Jamo code');
const code = codeMail?.match(/code to finish signing up is (\d{6})/)?.[1];
expect(Boolean(code), 'the 6-digit code arrives by email (through the encrypted queue)');

const stranger = newDevice();
let r = await call(stranger, 'POST', '/v1/signup/verify-email', { signupId, code });
expect(r.status === 400, 'another device cannot continue this sign-up');
r = await call(device, 'POST', '/v1/signup/verify-email', { signupId, code: code === '000000' ? '111111' : '000000' });
expect(r.status === 400 && r.body?.error?.code === 'validation_failed', 'a wrong code is refused');
r = await call(device, 'POST', '/v1/signup/verify-email', { signupId, code });
expect(r.status === 204, 'the right code verifies the email');

r = await call(device, 'POST', '/v1/signup/password', { signupId, password: 'password1234' });
expect(r.status === 400 && r.body?.error?.code === 'password_not_allowed', 'a breached password is refused');
r = await call(device, 'POST', '/v1/signup/password', { signupId, password: 'short' });
expect(r.status === 400 && r.body?.error?.code === 'password_not_allowed', 'a short password is refused');
r = await call(device, 'POST', '/v1/signup/password', { signupId, password });
expect(r.status === 204, 'a strong password is accepted');

r = await call(device, 'POST', '/v1/signup/totp', { signupId });
let secret = r.body?.secret;
expect(r.status === 201 && /^[A-Z2-7]{32}$/.test(secret ?? '') && r.body?.uri?.startsWith('otpauth://totp/'), 'authenticator secret and QR URI');
r = await call(device, 'POST', '/v1/signup/complete', { signupId, totpCode: await freshTotp(secret), deviceName: 'Test iPhone' });
expect(r.status === 201 && r.body?.recoveryCodes?.length === 10, 'sign-up completes with 10 recovery codes');
let token = r.body?.sessionToken;
const signupCodes = r.body?.recoveryCodes ?? [];

console.log('Sessions (ADR-0004)');
r = await call(device, 'GET', '/v1/me', undefined, { token });
expect(r.status === 200 && r.body?.preferredName === 'Amina' && r.body?.displayCurrency === 'KES', 'a signed request with the session reads the profile');
const replay = await call(device, 'GET', '/v1/me', undefined, { token, nonce: r.nonce });
expect(replay.status === 401, 'a replayed nonce is refused');
r = await call(device, 'GET', '/v1/me', undefined, { token, timestamp: String(Math.floor(Date.now() / 1000) - 300) });
expect(r.status === 401, 'an old timestamp is refused');
r = await call(stranger, 'GET', '/v1/me', undefined, { token });
expect(r.status === 401, 'a stolen token is useless without the device key');
// The local stack only (127.0.0.1); TLS at the edge is not part of the development stack.
// nosemgrep: typescript.react.security.react-insecure-request.react-insecure-request
r = await fetch(`${GATEWAY}/v1/me`, { headers: { authorization: `Bearer ${token}` } });
expect(r.status === 401, 'an unsigned request is refused');

console.log('Manual accounts (§6.2, §8.2)');
r = await call(device, 'GET', '/v1/accounts', undefined, { token });
expect(r.status === 200 && Array.isArray(r.body?.accounts) && r.body.accounts.length === 0, 'a new user has no accounts');
const mpesa = { kind: 'mobile_money', name: 'M-Pesa', currency: 'KES', balanceMinor: '1250050' };
r = await call(device, 'POST', '/v1/accounts', mpesa, { token });
const accountId = r.body?.id;
expect(r.status === 201 && r.body?.name === 'M-Pesa' && r.body?.balanceMinor === '1250050' && r.body?.currency === 'KES', 'an account is added');
r = await call(device, 'POST', '/v1/accounts', { kind: 'bank', name: 'Dollar account', currency: 'USD', balanceMinor: '-999999999999999999' }, { token });
expect(r.status === 201 && r.body?.balanceMinor === '-999999999999999999', 'an 18-digit negative balance stays exact');
r = await call(device, 'GET', '/v1/accounts', undefined, { token });
expect(r.status === 200 && r.body?.accounts?.length === 2 && r.body.accounts[0].id === accountId, 'both accounts are listed, oldest first');
r = await call(device, 'POST', '/v1/accounts/update', { id: accountId, balanceMinor: '99' }, { token });
expect(r.status === 200 && r.body?.balanceMinor === '99' && r.body?.name === 'M-Pesa', 'a balance is updated');
r = await call(device, 'POST', '/v1/accounts', { ...mpesa, balanceMinor: 1250050 }, { token });
expect(r.status === 400 && r.body?.error?.code === 'validation_failed', 'a balance sent as a JSON number is refused');
r = await call(device, 'POST', '/v1/accounts', { ...mpesa, currency: 'ABC' }, { token });
expect(r.status === 400, 'an unknown currency is refused');
r = await call(device, 'POST', '/v1/accounts/remove', { id: "1' OR '1'='1" }, { token });
expect(r.status === 400, 'a malformed account id is refused');
r = await call(stranger, 'GET', '/v1/accounts', undefined, { token });
expect(r.status === 401, 'accounts need the device key as well as the token');
// nosemgrep: typescript.react.security.react-insecure-request.react-insecure-request
const unsigned = await fetch(`${GATEWAY}/v1/accounts`, { headers: { authorization: `Bearer ${token}` } });
expect(unsigned.status === 401, 'an unsigned accounts request is refused');

// A second person (IDOR): they must not see, change or remove the first person's accounts.
const otherDevice = newDevice();
const otherEmail = `test-${randomUUID()}@example.com`;
r = await call(otherDevice, 'POST', '/v1/signup/start', { ...profile, email: otherEmail, preferredName: 'Baraka' });
const otherSignup = r.body?.signupId;
const otherCode = (await mailFor(otherEmail, 'Your Jamo code'))?.match(/code to finish signing up is (\d{6})/)?.[1];
await call(otherDevice, 'POST', '/v1/signup/verify-email', { signupId: otherSignup, code: otherCode });
await call(otherDevice, 'POST', '/v1/signup/password', { signupId: otherSignup, password: `amber meadow ${randomUUID()}` });
r = await call(otherDevice, 'POST', '/v1/signup/totp', { signupId: otherSignup });
const otherSecret = r.body?.secret;
r = await call(otherDevice, 'POST', '/v1/signup/complete', { signupId: otherSignup, totpCode: await freshTotp(otherSecret), deviceName: 'Other iPhone' });
const otherToken = r.body?.sessionToken;
expect(r.status === 201 && Boolean(otherToken), 'a second person signs up');
r = await call(otherDevice, 'GET', '/v1/accounts', undefined, { token: otherToken });
expect(r.status === 200 && r.body?.accounts?.length === 0, "they see none of the first person's accounts");
r = await call(otherDevice, 'POST', '/v1/accounts/update', { id: accountId, name: 'Mine now' }, { token: otherToken });
expect(r.status === 404 && r.body?.error?.code === 'not_found', "they cannot rename the first person's account");
r = await call(otherDevice, 'POST', '/v1/accounts/remove', { id: accountId }, { token: otherToken });
expect(r.status === 404, "they cannot remove the first person's account");
r = await call(device, 'GET', '/v1/accounts', undefined, { token });
expect(r.body?.accounts?.find((a) => a.id === accountId)?.name === 'M-Pesa', "the first person's account is unchanged");

console.log('Manual transactions (threat model phase-2-transactions)');
// The account's balance is 99 here.
const lunch = { accountId, amountMinor: '-2500', description: 'Lunch at Java', counterparty: 'Java House', category: 'food', postedAt: new Date().toISOString() };
r = await call(device, 'POST', '/v1/transactions', lunch, { token });
const lunchId = r.body?.transaction?.id;
expect(r.status === 201 && r.body?.transaction?.amountMinor === '-2500' && r.body?.transaction?.currency === 'KES' && r.body?.account?.balanceMinor === '-2401', 'a transaction is recorded and moves the balance');
r = await call(device, 'POST', '/v1/transactions/update', { id: lunchId, amountMinor: '-3000', category: 'entertainment' }, { token });
expect(r.status === 200 && r.body?.transaction?.category === 'entertainment' && r.body?.account?.balanceMinor === '-2901', 'an edit moves the balance by the difference');
// Twenty adds at once on one account: the row lock must not lose any of them.
const burst = await Promise.all(
  Array.from({ length: 20 }, () => call(device, 'POST', '/v1/transactions', { ...lunch, amountMinor: '100', category: 'income', description: 'Tip' }, { token })),
);
expect(burst.every((b) => b.status === 201), 'twenty concurrent transactions are all recorded');
r = await call(device, 'GET', '/v1/accounts', undefined, { token });
expect(r.body?.accounts?.find((a) => a.id === accountId)?.balanceMinor === '-901', 'and the balance counts every one of them');
r = await call(device, 'POST', '/v1/transactions/list', { accountId, limit: 5 }, { token });
expect(r.status === 200 && r.body?.transactions?.length === 5 && r.body?.more === true, 'transactions come back a page at a time');
r = await call(device, 'POST', '/v1/transactions', { ...lunch, amountMinor: -2500 }, { token });
expect(r.status === 400, 'an amount sent as a JSON number is refused');
r = await call(device, 'POST', '/v1/transactions', { ...lunch, amountMinor: '0' }, { token });
expect(r.status === 400, 'a zero amount is refused');
r = await call(device, 'POST', '/v1/transactions', { ...lunch, currency: 'USD' }, { token });
expect(r.status === 400, 'a transaction cannot choose its own currency');
r = await call(device, 'POST', '/v1/transactions', { ...lunch, amountMinor: '-999999999999999999', category: 'fees' }, { token });
expect(r.status === 400 && r.body?.error?.code === 'validation_failed', 'a balance past 18 digits is refused');
r = await call(device, 'GET', '/v1/accounts', undefined, { token });
expect(r.body?.accounts?.find((a) => a.id === accountId)?.balanceMinor === '-901', 'and the refused change wrote nothing');
r = await call(stranger, 'POST', '/v1/transactions/list', {}, { token });
expect(r.status === 401, 'transactions need the device key as well as the token');
r = await call(otherDevice, 'POST', '/v1/transactions/list', { accountId }, { token: otherToken });
expect(r.status === 200 && r.body?.transactions?.length === 0, "the second person sees none of the first person's transactions");
r = await call(otherDevice, 'POST', '/v1/transactions', { ...lunch, amountMinor: '-1' }, { token: otherToken });
expect(r.status === 404, "they cannot post to the first person's account");
r = await call(otherDevice, 'POST', '/v1/transactions/update', { id: lunchId, amountMinor: '-1' }, { token: otherToken });
expect(r.status === 404, "they cannot change the first person's transaction");
r = await call(otherDevice, 'POST', '/v1/transactions/remove', { id: lunchId }, { token: otherToken });
expect(r.status === 404, "they cannot remove the first person's transaction");
r = await call(device, 'POST', '/v1/transactions/remove', { id: lunchId }, { token });
expect(r.status === 200 && r.body?.account?.balanceMinor === '2099', 'removing a transaction moves the balance back');

console.log('Display currency and exchange rates (threat model phase-2-display-currency)');
r = await call(device, 'GET', '/v1/fx', undefined, { token });
expect(
  r.status === 200 && r.body?.base === 'USD' && Array.isArray(r.body.rates) &&
    r.body.rates.every((x) => /^[A-Z]{3}$/.test(x.currency) && x.currency !== 'USD' && /^\d{1,16}(\.\d{1,12})?$/.test(x.perUsd)),
  'exchange rates are served against USD, as exact decimals',
);
r = await call(stranger, 'GET', '/v1/fx', undefined, { token });
expect(r.status === 401, 'rates need the device key as well as the token');
r = await call(device, 'POST', '/v1/me/display-currency', { displayCurrency: 'ABC' }, { token });
expect(r.status === 400, 'an unknown currency code is refused');
r = await call(device, 'POST', '/v1/me/display-currency', { displayCurrency: 'USD', userId: 'x' }, { token });
expect(r.status === 400, 'a body naming a user is refused');
r = await call(device, 'POST', '/v1/me/display-currency', { displayCurrency: 'USD' }, { token });
expect(r.status === 200 && r.body?.displayCurrency === 'USD', 'the display currency changes');
r = await call(otherDevice, 'GET', '/v1/me', undefined, { token: otherToken });
expect(r.status === 200 && r.body?.displayCurrency !== 'USD', "the second person's currency is unchanged");
r = await call(device, 'POST', '/v1/me/display-currency', { displayCurrency: 'KES' }, { token });
expect(r.status === 200 && r.body?.displayCurrency === 'KES', 'and changes back');

console.log('Goals (threat model phase-2-goals)');
r = await call(device, 'POST', '/v1/goals', { name: 'School fees', targetMinor: '15000000', currency: 'KES', dueDate: '2027-01-05', linkedAccountId: accountId }, { token });
const goalId = r.body?.id;
expect(r.status === 201 && r.body?.linkedAccountId === accountId && r.body?.dueDate === '2027-01-05' && r.body?.savedMinor === '0', 'a goal is set, linked to an account');
r = await call(device, 'POST', '/v1/goals', { name: 'Holiday', targetMinor: '100000', currency: 'USD', linkedAccountId: accountId }, { token });
expect(r.status === 400, "a goal cannot link to an account in another currency");
r = await call(device, 'POST', '/v1/goals', { name: 'Holiday', targetMinor: '0', currency: 'KES' }, { token });
expect(r.status === 400, 'a zero target is refused');
r = await call(device, 'POST', '/v1/goals', { name: 'Holiday', targetMinor: '100', currency: 'KES', dueDate: '2027-02-30' }, { token });
expect(r.status === 400, 'an impossible due date is refused');
r = await call(device, 'GET', '/v1/goals', undefined, { token });
expect(r.status === 200 && r.body?.goals?.length === 1 && r.body.goals[0].name === 'School fees', 'goals are listed');
r = await call(otherDevice, 'GET', '/v1/goals', undefined, { token: otherToken });
expect(r.status === 200 && r.body?.goals?.length === 0, "the second person sees none of the first person's goals");
r = await call(otherDevice, 'POST', '/v1/goals/update', { id: goalId, name: 'Mine now' }, { token: otherToken });
expect(r.status === 404, "they cannot change the first person's goal");
r = await call(otherDevice, 'POST', '/v1/goals', { name: 'Spy', targetMinor: '1', currency: 'KES', linkedAccountId: accountId }, { token: otherToken });
expect(r.status === 404, "they cannot link a goal to the first person's account");
r = await call(device, 'POST', '/v1/goals', { name: 'Savings', targetMinor: '1', currency: 'KES' }, { token });
const unlinkedGoal = r.body?.id;
r = await call(device, 'POST', '/v1/goals/update', { id: unlinkedGoal, savedMinor: '500' }, { token });
expect(r.status === 200 && r.body?.savedMinor === '500', 'an unlinked goal records what is saved');
r = await call(device, 'POST', '/v1/goals/remove', { id: unlinkedGoal }, { token });
expect(r.status === 204, 'a goal is removed');
r = await call(stranger, 'GET', '/v1/goals', undefined, { token });
expect(r.status === 401, 'goals need the device key as well as the token');

console.log('Export my data (threat model phase-2-export-data)');
// More than one export page (50), so paging is exercised against Postgres.
const many = await Promise.all(
  Array.from({ length: 60 }, (_, i) => call(device, 'POST', '/v1/transactions', { ...lunch, amountMinor: '1', category: 'income', description: `Export ${i}` }, { token })),
);
expect(many.every((m) => m.status === 201), 'sixty more transactions are recorded');
r = await call(stranger, 'POST', '/v1/export', {}, { token });
expect(r.status === 401, 'an export needs the device key as well as the token');
r = await call(device, 'POST', '/v1/export', { userId: randomUUID() }, { token });
expect(r.status === 400, 'an export cannot name a user');
r = await call(device, 'POST', '/v1/export', {}, { token });
const exported = r.body;
expect(r.status === 200 && exported?.profile?.email === email && exported?.devices?.length === 1, 'the export has the profile and devices');
expect(exported?.accounts?.some((a) => a.id === accountId) && exported?.goals?.length === 1, 'and the accounts and goals');
const exportedIds = new Set(exported?.transactions?.map((t) => t.id));
expect(exportedIds.size === exported?.transactions?.length && many.every((m) => exportedIds.has(m.body.transaction.id)), 'and every transaction exactly once, across pages');
expect(!/argon2|secret|Hash|publicKey/i.test(JSON.stringify(exported)), 'and no keys, secrets or hashes');
r = await call(otherDevice, 'POST', '/v1/export', {}, { token: otherToken });
expect(r.status === 200 && r.body?.transactions?.length === 0 && r.body?.profile?.email !== email, "the second person's export has none of the first person's data");
await call(device, 'POST', '/v1/export', {}, { token });
r = await call(device, 'POST', '/v1/export', {}, { token });
expect(r.status === 200, 'a third export the same day is allowed');
r = await call(device, 'POST', '/v1/export', {}, { token });
expect(r.status === 429 && r.body?.error?.code === 'rate_limited', 'a fourth is refused');

r = await call(device, 'POST', '/v1/accounts/remove', { id: accountId }, { token });
expect(r.status === 204, 'the owner removes an account');
r = await call(device, 'GET', '/v1/accounts', undefined, { token });
expect(r.body?.accounts?.length === 1 && !r.body.accounts.some((a) => a.id === accountId), 'and it is gone');
r = await call(device, 'POST', '/v1/transactions/list', { accountId }, { token });
expect(r.status === 200 && r.body?.transactions?.length === 0, 'its transactions went with it');
r = await call(device, 'GET', '/v1/goals', undefined, { token });
expect(r.body?.goals?.find((g) => g.id === goalId)?.linkedAccountId === null, 'a goal linked to it stays, unlinked');

console.log('Step-up (§5.4)');
r = await call(device, 'POST', '/v1/step-up', { totpCode: wrongTotp(secret) }, { token });
expect(r.status === 400 && r.body?.error?.code === 'validation_failed', 'a wrong authenticator code is refused');
const stepCode = await freshTotp(secret);
r = await call(device, 'POST', '/v1/step-up', { totpCode: stepCode }, { token });
const steppedUp = r.body?.sessionToken;
expect(r.status === 201 && /^[A-Za-z0-9_-]{43}$/.test(steppedUp ?? '') && steppedUp !== token, 'step-up issues a new session token');
r = await call(device, 'GET', '/v1/me', undefined, { token });
expect(r.status === 401, 'the token from before step-up stops working');
token = steppedUp;
r = await call(device, 'GET', '/v1/me', undefined, { token });
expect(r.status === 200, 'the new token works');
r = await call(device, 'POST', '/v1/step-up', { totpCode: stepCode }, { token });
expect(r.status === 400, 'an authenticator code cannot be used twice');

console.log('Security Centre and devices (§6.2, §14.8)');
r = await call(device, 'GET', '/v1/security', undefined, { token });
const firstDevice = r.body?.devices?.[0];
expect(
  r.status === 200 && r.body?.devices?.length === 1 && firstDevice?.current === true && firstDevice?.name === 'Test iPhone' && firstDevice?.coolingOffUntil === null,
  'the sign-up device is listed, current and not in cooling-off',
);
expect(r.body?.recoveryCodesRemaining === 10, '10 recovery codes remain');
r = await call(device, 'POST', '/v1/recovery-codes', undefined, { token });
const currentCodes = r.body?.recoveryCodes ?? [];
expect(r.status === 201 && r.body?.recoveryCodes?.length === 10 && !r.body.recoveryCodes.some((c) => signupCodes.includes(c)), 'new recovery codes replace the old ones');
expect(Boolean(await mailFor(email, 'New Jamo recovery codes')), 'the owner is emailed about new recovery codes');

const phone = newDevice();
r = await call(phone, 'POST', '/v1/sign-in', { email, password, totpCode: await freshTotp(secret), deviceName: 'Second iPhone' });
const phoneToken = r.body?.sessionToken;
expect(r.status === 201 && Boolean(phoneToken), 'a second device signs in');
expect(Boolean(await mailFor(email, 'New device signed in to Jamo')), 'the owner is emailed about the new device');
r = await call(phone, 'GET', '/v1/security', undefined, { token: phoneToken });
const phoneEntry = r.body?.devices?.find((d) => d.current);
expect(r.status === 200 && r.body?.devices?.length === 2 && phoneEntry?.coolingOffUntil !== null && Date.parse(phoneEntry?.coolingOffUntil) > Date.now() + 23 * 3600_000, 'the new device is in 24-hour cooling-off');
r = await call(phone, 'POST', '/v1/recovery-codes', undefined, { token: phoneToken });
expect(r.status === 403 && r.body?.error?.code === 'cooling_off', 'a device in cooling-off cannot get new recovery codes');
r = await call(phone, 'POST', '/v1/export', {}, { token: phoneToken });
expect(r.status === 403 && r.body?.error?.code === 'cooling_off', 'a device in cooling-off cannot export');
r = await call(phone, 'POST', '/v1/devices/remove', { deviceId: firstDevice?.id }, { token: phoneToken });
expect(r.status === 403 && r.body?.error?.code === 'cooling_off', 'a device in cooling-off cannot remove an older device');
r = await call(device, 'POST', '/v1/devices/remove', { deviceId: randomUUID() }, { token });
expect(r.status === 404 && r.body?.error?.code === 'not_found', 'a device that is not yours is not found');
r = await call(device, 'POST', '/v1/devices/remove', { deviceId: "1' OR '1'='1" }, { token });
expect(r.status === 400, 'a malformed device id is refused');
r = await call(device, 'POST', '/v1/devices/remove', { deviceId: phoneEntry?.id }, { token });
expect(r.status === 204, 'an older device removes the new one');
r = await call(phone, 'GET', '/v1/me', undefined, { token: phoneToken });
expect(r.status === 401, 'the removed device is signed out');
expect(Boolean(await mailFor(email, 'A device was removed from your Jamo account')), 'the owner is emailed about the removal');

const tablet = newDevice();
r = await call(tablet, 'POST', '/v1/sign-in', { email, password, totpCode: await freshTotp(secret), deviceName: 'Test iPad' });
const tabletToken = r.body?.sessionToken;
r = await call(tablet, 'GET', '/v1/security', undefined, { token: tabletToken });
const tabletId = r.body?.devices?.find((d) => d.current)?.id;
r = await call(tablet, 'POST', '/v1/devices/remove', { deviceId: tabletId }, { token: tabletToken });
expect(r.status === 204, 'a device in cooling-off can remove itself');
r = await call(tablet, 'GET', '/v1/me', undefined, { token: tabletToken });
expect(r.status === 401, 'and is signed out');

console.log('Recovery (§5.5, ADR-0027)');
// Recovery steps share 10 requests a minute per IP address (§9.4), so this section makes 9;
// the other refusals are covered by backend/test/unit/recovery.spec.ts.
// Lost authenticator: a recovery code and the password, then a new authenticator.
const recoveryWindowStart = Date.now();
const lost = newDevice();
r = await call(lost, 'POST', '/v1/recover/code/start', { email, password, recoveryCode: signupCodes[0] });
const refusedRecovery = r.body?.error;
expect(r.status === 401, 'a replaced recovery code is refused');
r = await call(lost, 'POST', '/v1/recover/code/start', { email, password: `${password}x`, recoveryCode: currentCodes[0] });
expect(r.status === 401 && r.body?.error?.message === refusedRecovery?.message, 'a wrong password gets the same error');
r = await call(lost, 'POST', '/v1/recover/code/start', { email, password, recoveryCode: currentCodes[0] });
const newSecret = r.body?.secret;
const codeRecoveryId = r.body?.recoveryId;
expect(r.status === 201 && /^[A-Z2-7]{32}$/.test(newSecret ?? '') && newSecret !== secret, 'a recovery code and the password start recovery with a new authenticator');
r = await call(stranger, 'POST', '/v1/recover/code/complete', { recoveryId: codeRecoveryId, totpCode: totp(newSecret), deviceName: 'Stranger' });
expect(r.status === 400, 'another device cannot finish this recovery');
r = await call(lost, 'POST', '/v1/recover/code/complete', { recoveryId: codeRecoveryId, totpCode: await freshTotp(newSecret), deviceName: 'Recovered iPhone' });
const lostToken = r.body?.sessionToken;
expect(r.status === 201 && /^[A-Za-z0-9_-]{43}$/.test(lostToken ?? ''), 'the first code from the new authenticator finishes recovery');
expect(Boolean(await mailFor(email, 'Your Jamo account was recovered')), 'the owner is emailed that recovery was used');
r = await call(lost, 'GET', '/v1/security', undefined, { token: lostToken });
const lostEntry = r.body?.devices?.find((d) => d.current);
expect(r.status === 200 && Date.parse(lostEntry?.coolingOffUntil) > Date.now() + 23 * 3600_000 && r.body?.recoveryCodesRemaining === 9, 'the recovered device is in cooling-off and the code is spent');
r = await call(newDevice(), 'POST', '/v1/sign-in', { email, password, totpCode: totp(secret), deviceName: 'Test iPhone' });
expect(r.status === 401, 'the old authenticator no longer works');
r = await call(device, 'POST', '/v1/devices/remove', { deviceId: lostEntry?.id }, { token });
expect(r.status === 204, 'an older device cancels the recovered device');
r = await call(lost, 'GET', '/v1/me', undefined, { token: lostToken });
expect(r.status === 401, 'and it is signed out');
secret = newSecret;

// Forgotten password: an emailed code and an authenticator code, then a new password.
const forgot = newDevice();
r = await call(forgot, 'POST', '/v1/recover/email/start', { email });
const emailRecoveryId = r.body?.recoveryId;
expect(r.status === 201 && /^[A-Za-z0-9_-]{43}$/.test(emailRecoveryId ?? ''), 'email recovery starts');
const recoveryMail = await mailFor(email, 'Your Jamo recovery code');
const recoveryCode = recoveryMail?.match(/reset your password is (\d{6})/)?.[1];
expect(Boolean(recoveryCode) && !/https?:/.test(recoveryMail ?? ''), 'a 6-digit code arrives by email, with no link');
r = await call(forgot, 'POST', '/v1/recover/email/verify', { recoveryId: emailRecoveryId, code: recoveryCode === '000000' ? '111111' : '000000', totpCode: totp(secret) });
expect(r.status === 401, 'a wrong emailed code is refused');
r = await call(forgot, 'POST', '/v1/recover/email/verify', { recoveryId: emailRecoveryId, code: recoveryCode, totpCode: await freshTotp(secret) });
expect(r.status === 204, 'the emailed code and an authenticator code verify');
const newPassword = `violet harbour ${randomUUID()}`;
r = await call(forgot, 'POST', '/v1/recover/email/complete', { recoveryId: emailRecoveryId, password: newPassword, deviceName: 'Forgot iPhone' });
expect(r.status === 201 && /^[A-Za-z0-9_-]{43}$/.test(r.body?.sessionToken ?? ''), 'a new password finishes recovery');
r = await call(newDevice(), 'POST', '/v1/sign-in', { email, password, totpCode: totp(secret), deviceName: 'Test iPhone' });
expect(r.status === 401, 'the old password no longer works');
password = newPassword;

console.log('Recovery by approval from another device (ADR-0028)');
// The steps above used 9 of the 10 recovery requests a minute, so wait for a fresh window.
const wait = recoveryWindowStart + 61_000 - Date.now();
if (wait > 0) {
  console.log(`  (waiting ${Math.ceil(wait / 1000)} s for the recovery rate-limit window)`);
  await new Promise((resolve) => setTimeout(resolve, wait));
}
const newPhone = newDevice();
r = await call(newPhone, 'POST', '/v1/recover/device/start', { email, password, deviceName: 'Approved iPhone' });
const approvalId = r.body?.recoveryId;
const approvalCode = r.body?.approvalCode;
expect(r.status === 201 && /^\d{6}$/.test(approvalCode ?? ''), 'the password starts a request and the new device gets a code to show');
r = await call(newPhone, 'POST', '/v1/recover/device/complete', { recoveryId: approvalId });
expect(r.status === 201 && r.body?.approved === false && r.body?.sessionToken === undefined, 'the new device waits until it is approved');
r = await call(device, 'GET', '/v1/security', undefined, { token });
expect(r.status === 200 && r.body?.approvalRequest?.deviceName === 'Approved iPhone', 'the older device sees the request');
r = await call(device, 'POST', '/v1/approvals/approve', { code: approvalCode === '000000' ? '111111' : '000000' }, { token });
expect(r.status === 400, 'a wrong code does not approve it');
r = await call(device, 'POST', '/v1/approvals/approve', { code: approvalCode }, { token });
expect(r.status === 204, 'the older device approves with the code the new one shows');
r = await call(newPhone, 'POST', '/v1/recover/device/complete', { recoveryId: approvalId });
const approvedToken = r.body?.sessionToken;
expect(r.status === 201 && r.body?.approved === true && /^[A-Za-z0-9_-]{43}$/.test(approvedToken ?? ''), 'the new device is signed in');
r = await call(newPhone, 'GET', '/v1/security', undefined, { token: approvedToken });
const approvedEntry = r.body?.devices?.find((d) => d.current);
expect(r.status === 200 && Date.parse(approvedEntry?.coolingOffUntil) > Date.now() + 23 * 3600_000 && r.body?.approvalRequest === null, 'it is in cooling-off and the request is closed');
expect(Boolean(await mailFor(email, 'Your Jamo account was recovered', 'approved from another of your devices')), 'the owner is emailed');

console.log('Sign-out (§5.6)');
r = await call(device, 'POST', '/v1/sign-out', undefined, { token });
expect(r.status === 204, 'sign-out');
r = await call(device, 'GET', '/v1/me', undefined, { token });
expect(r.status === 401, 'the session no longer works after sign-out');
r = await call(device, 'POST', '/v1/sign-in', { email, password, totpCode: totp(secret), deviceName: 'Test iPhone' });
expect(r.status === 401, 'a signed-out device key cannot sign in again');

console.log('Sign-in (§5.7)');
const laptop = newDevice();
r = await call(laptop, 'POST', '/v1/sign-in', { email, password: `${password}x`, totpCode: totp(secret), deviceName: 'Test iPhone' });
const wrongPassword = r.body?.error;
expect(r.status === 401, 'a wrong password is refused');
r = await call(laptop, 'POST', '/v1/sign-in', { email: `nobody-${randomUUID()}@example.com`, password, totpCode: totp(secret), deviceName: 'Test iPhone' });
expect(r.status === 401 && r.body?.error?.code === wrongPassword?.code && r.body?.error?.message === wrongPassword?.message, 'an unknown email gets the identical error');
r = await call(laptop, 'POST', '/v1/sign-in', { email, password, totpCode: await freshTotp(secret), deviceName: 'Test iPhone' });
expect(r.status === 201 && /^[A-Za-z0-9_-]{43}$/.test(r.body?.sessionToken ?? ''), 'sign-in on a new device with password and authenticator code');
token = r.body?.sessionToken;
r = await call(laptop, 'GET', '/v1/me', undefined, { token });
expect(r.status === 200, 'the new session works');

const again = await call(newDevice(), 'POST', '/v1/signup/start', profile);
expect(again.status === 201 && Boolean(again.body?.signupId), 'signing up again with the same email looks the same');
expect(Boolean(await mailFor(email, 'Someone tried to sign up with your email')), "the owner is told instead of getting a code");

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed === 0 ? 0 : 1);
