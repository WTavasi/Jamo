// Used by verify-zones.sh. Runs inside a service container (piped to `node -`), logs in to
// Vault with that service's own AppRole credentials (/run/vault) and prints the HTTP status
// of one request. ADR-0024.
//
//   node - GET kv/data/jamo/deks/global
//   node - POST transit/sign/sig-audit-checkpoint '{"input":"AA=="}'
'use strict';
const fs = require('node:fs');

const [method, path, body] = process.argv.slice(2);
const address = process.env.VAULT_ADDR;
if (!fs.existsSync('/run/vault/role_id')) {
  console.log('no-credentials');
  process.exit(0);
}
if (!/^(GET|POST|DELETE)$/.test(method ?? '') || !/^[a-z0-9_/-]+$/.test(path ?? '') || !address) {
  console.log('bad-probe-arguments');
  process.exit(0);
}
const read = (name) => fs.readFileSync(`/run/vault/${name}`, 'utf8').trim();

async function main() {
  const login = await fetch(`${address}/v1/auth/approle/login`, {
    method: 'POST',
    body: JSON.stringify({ role_id: read('role_id'), secret_id: read('secret_id') }),
    signal: AbortSignal.timeout(3000),
  });
  if (login.status !== 200) return `login-${login.status}`;
  const token = (await login.json()).auth.client_token;
  const response = await fetch(`${address}/v1/${path}`, {
    method,
    headers: { 'X-Vault-Token': token },
    ...(body === undefined ? {} : { body }),
    signal: AbortSignal.timeout(3000),
  });
  return String(response.status);
}

main().then(
  (result) => console.log(result),
  (error) => console.log(error.cause?.code ?? error.name),
);
