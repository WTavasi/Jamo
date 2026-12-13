#!/bin/sh
# Checks the running stack against ADR-0008 (trust zones), ADR-0009 (egress), ADR-0011
# (append-only audit log) and ADR-0024 (key management and migrations).
# Run from anywhere after `docker compose up -d --wait`. Exits non-zero on any failure.
set -u
cd "$(dirname "$0")/../.."

PASS=0
FAIL=0
WARN=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }
warn() { WARN=$((WARN + 1)); printf '  WARN  %s\n' "$1"; }

# Docker Desktop's userspace networking forwards traffic from bridge networks even with IP
# masquerading off, so the edge network cannot be sealed there. On Linux (CI, servers) it is.
case "$(docker info --format '{{.OperatingSystem}}' 2>/dev/null)" in
  *"Docker Desktop"*) DESKTOP=1 ;;
  *) DESKTOP=0 ;;
esac

# tcp <service> <host> <port> -> prints open | ECONNREFUSED | EHOSTUNREACH | timeout | ...
tcp() {
  docker compose exec -T "$1" node -e '
    const s = require("net").connect({ host: process.argv[1], port: Number(process.argv[2]), timeout: 2000 });
    s.on("connect", () => { console.log("open"); process.exit(0); });
    s.on("error", (e) => { console.log(e.code || "error"); process.exit(0); });
    s.on("timeout", () => { console.log("timeout"); process.exit(0); });
  ' "$2" "$3" 2>/dev/null | tr -d '\r'
}

expect_open() { r=$(tcp "$1" "$2" "$3"); [ "$r" = open ] && ok "$4" || bad "$4 (got: $r)"; }
expect_closed() {
  r=$(tcp "$1" "$2" "$3")
  case "$r" in
    open) bad "$4 (connection opened)" ;;
    "") bad "$4 (no answer: is $1 running?)" ;;
    *) ok "$4 ($r)" ;;
  esac
}

# connect_via_proxy <target host:port> -> HTTP status of the proxy's answer to CONNECT
connect_via_proxy() {
  docker compose exec -T integrations node -e '
    const s = require("net").connect({ host: "172.31.4.30", port: 4750, timeout: 15000 }, () => {
      s.write(`CONNECT ${process.argv[1]} HTTP/1.1\r\nHost: ${process.argv[1]}\r\n\r\n`);
    });
    s.once("data", (d) => { console.log(String(d).split(" ")[1]); process.exit(0); });
    s.on("error", (e) => { console.log(e.code); process.exit(0); });
    s.on("timeout", () => { console.log("timeout"); process.exit(0); });
  ' "$1" 2>/dev/null | tr -d '\r'
}

expect_proxy_denies() {
  r=$(connect_via_proxy "$1")
  case "$r" in "") bad "proxy refuses $1 (no answer: is integrations running?)" ;; 2*) bad "proxy refuses $1 (got: $r)" ;; *) ok "proxy refuses $1 ($r)" ;; esac
}

psql_super() { docker compose exec -T postgres psql -U postgres -d jamo -tAc "$1" | tr -d '\r'; }

# vault_as <service> <METHOD> <path> [json body] -> HTTP status, using that service's AppRole.
vault_as() {
  svc=$1
  shift
  docker compose exec -T "$svc" node - "$@" < infra/scripts/vault-probe.cjs 2>/dev/null | tr -d '\r'
}
expect_vault() {
  r=$(vault_as "$1" "$2" "$3" ${5:+"$5"})
  [ "$r" = "$4" ] && ok "$6" || bad "$6 (got: $r)"
}

echo "Edge (Z1)"
code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/health)
[ "$code" = 200 ] && ok "gateway health reachable from the host" || bad "gateway health (got $code)"
body=$(curl -s http://127.0.0.1:8080/accounts)
echo "$body" | grep -Eq '^\{"error":\{"code":"not_found","message":"[^"]+","requestId":"[A-Za-z0-9_-]{22}"\}\}$' \
  && ok "unknown route answered with the safe error shape only" || bad "safe error shape (got $body)"
expect_open gateway 172.31.2.11 3000 "gateway -> identity (allowed)"
expect_open gateway 172.31.2.12 3000 "gateway -> portfolio (allowed)"
expect_closed gateway 172.31.3.20 5432 "gateway -> postgres blocked"
expect_closed gateway 172.31.3.21 6379 "gateway -> redis blocked"
expect_closed gateway 172.31.3.22 8200 "gateway -> vault blocked"
expect_closed gateway 172.31.6.14 3000 "gateway -> audit-sink blocked"
r=$(tcp gateway 1.1.1.1 443)
if [ "$r" != open ]; then ok "gateway -> internet blocked ($r)"
elif [ "$DESKTOP" = 1 ]; then warn "gateway -> internet reachable on Docker Desktop (known local-only gap; enforced on Linux and in CI)"
else bad "gateway -> internet blocked (connection opened)"; fi

echo "Edge data (ADR-0020)"
# redis_as <service> <host> <acl-user> <secret> <command...> -> first reply line, sent from
# inside <service> with that service's own Redis credentials.
redis_as() {
  svc=$1 host=$2 user=$3 secret=$4
  shift 4
  docker compose exec -T -e PROBE_HOST="$host" -e PROBE_USER="$user" -e PROBE_SECRET="$secret" \
    "$svc" node - "$@" < infra/scripts/redis-probe.cjs 2>/dev/null | tr -d '\r'
}
edge() { redis_as gateway 172.31.7.20 gateway edge_redis_gateway_password "$@"; }
expect_open gateway 172.31.7.20 6379 "gateway -> edge-redis (allowed)"
for svc in identity portfolio integrations audit-sink; do
  expect_closed "$svc" 172.31.7.20 6379 "$svc -> edge-redis blocked"
done
r=$(edge SET nonce:verify-zones 1 EX 5 NX)
[ "$r" = "+OK" ] && ok "gateway can store a nonce" || bad "gateway nonce write (got $r)"
r=$(edge SET nonce:verify-zones 1 EX 5 NX)
[ "$r" = '$-1' ] && ok "a repeated nonce is refused (SET NX)" || bad "nonce replay (got $r)"
r=$(edge GET identity:x)
echo "$r" | grep -q NOPERM && ok "gateway user is limited to nonce: and rl: keys" || bad "edge ACL key limit (got $r)"
r=$(edge KEYS '*')
echo "$r" | grep -q NOPERM && ok "gateway user cannot list keys" || bad "edge ACL command limit (got $r)"
r=$(docker compose exec -T edge-redis redis-cli ping 2>&1 | tr -d '\r')
case "$r" in
  *PONG*) bad "edge-redis answered without authentication" ;;
  "") bad "edge-redis unauthenticated check (no answer: is edge-redis running?)" ;;
  *) ok "edge-redis refuses unauthenticated clients" ;;
esac
r=$(docker compose exec -T edge-redis sh -c 'REDISCLI_AUTH="$(cat /run/secrets/edge_redis_healthcheck_password)" redis-cli --no-auth-warning --user healthcheck config get maxmemory-policy' 2>&1 | tr -d '\r' | tail -1)
[ "$r" = noeviction ] && ok "edge-redis never evicts (noeviction)" || bad "edge-redis eviction policy (got $r)"

echo "Core (Z2)"
expect_open identity 172.31.3.20 5432 "identity -> postgres (allowed)"
expect_open identity 172.31.6.14 3000 "identity -> audit-sink (allowed)"
expect_closed identity 1.1.1.1 443 "identity -> internet blocked"
expect_closed identity 172.31.4.30 4750 "identity -> egress proxy blocked"

echo "Integration (Z2b)"
expect_closed integrations 172.31.2.11 3000 "integrations -> identity (core address) blocked"
expect_closed integrations 172.31.3.11 3000 "integrations -> identity (data address) not listening"
expect_closed integrations 1.1.1.1 443 "integrations -> internet directly blocked"
expect_closed gateway 172.31.3.13 3000 "gateway -> integrations blocked"
expect_closed portfolio 172.31.3.13 3000 "portfolio -> integrations has no inbound listener"

echo "Egress (Z4, ADR-0009)"
expect_proxy_denies 169.254.169.254:80
expect_proxy_denies 127.0.0.1:443
expect_proxy_denies 10.0.0.1:443
expect_proxy_denies 172.31.3.20:5432
expect_proxy_denies 100.64.0.1:443
expect_proxy_denies "[::1]:443"
expect_proxy_denies example.com:443
expect_proxy_denies localhost:443

echo "Data (Z3)"
r=$(psql_super "select has_schema_privilege('portfolio_svc','identity','USAGE')")
[ "$r" = f ] && ok "portfolio_svc cannot use the identity schema" || bad "portfolio_svc on identity schema (got $r)"
r=$(psql_super "select count(*) from pg_roles where rolname like '%_svc' and (rolsuper or rolcreaterole or rolcreatedb or rolbypassrls)")
[ "$r" = 0 ] && ok "no service role is privileged" || bad "privileged service roles: $r"
r=$(psql_super "select string_agg(distinct privilege_type, ',') from (select (aclexplode(defaclacl)).privilege_type, (aclexplode(defaclacl)).grantee from pg_default_acl d join pg_namespace n on n.oid = d.defaclnamespace where n.nspname = 'audit' and d.defaclobjtype = 'r') x where grantee = 'audit_svc'::regrole")
[ "$r" = "INSERT,SELECT" ] && ok "audit_svc gets INSERT and SELECT only (ADR-0011)" || bad "audit_svc default privileges: $r"
r=$(docker compose exec -T redis redis-cli ping 2>&1 | tr -d '\r')
case "$r" in
  *PONG*) bad "redis answered without authentication" ;;
  "") bad "redis unauthenticated check (no answer: is redis running?)" ;;
  *) ok "redis refuses unauthenticated clients" ;;
esac
r=$(docker compose exec -T redis sh -c 'REDISCLI_AUTH="$(cat /run/secrets/redis_healthcheck_password)" redis-cli --no-auth-warning --user healthcheck get identity:x' 2>&1 | tr -d '\r')
echo "$r" | grep -q NOPERM && ok "redis users are limited by ACL" || bad "redis ACL (got $r)"
r=$(redis_as identity 172.31.3.21 identity redis_identity_password SET identity:verify-zones 1 EX 5)
[ "$r" = "+OK" ] && ok "identity can use its own Redis keys" || bad "identity -> redis (got $r)"
r=$(redis_as identity 172.31.3.21 identity redis_identity_password GET portfolio:x)
echo "$r" | grep -q NOPERM && ok "identity cannot read portfolio's Redis keys" || bad "identity -> portfolio keys (got $r)"
r=$(redis_as portfolio 172.31.3.21 portfolio redis_portfolio_password FLUSHALL)
echo "$r" | grep -q NOPERM && ok "services cannot run dangerous Redis commands" || bad "portfolio FLUSHALL (got $r)"


echo "Migrations and audit log (ADR-0011, ADR-0024)"
r=$(docker inspect --format '{{.State.Status}} {{.State.ExitCode}}' "$(docker compose ps -aq migrate)" 2>/dev/null)
[ "$r" = "exited 0" ] && ok "migrations ran and exited cleanly" || bad "migrate exit code (got: $r)"
r=$(psql_super "select string_agg(name, ',' order by name) from meta.schema_migrations")
want=$(ls backend/prisma/migrations | grep -E '^[0-9]{4}_.*\.sql$' | sort | paste -sd, -)
[ -n "$want" ] && [ "$r" = "$want" ] && ok "migrations recorded: $r" || bad "migrations recorded (got: $r, want: $want)"
r=$(psql_super "select has_table_privilege('audit_svc','audit.events','UPDATE') or has_table_privilege('audit_svc','audit.events','DELETE') or has_table_privilege('audit_svc','audit.events','TRUNCATE')")
[ "$r" = f ] && ok "audit_svc cannot update, delete or truncate audit events" || bad "audit_svc change rights (got $r)"
r=$(psql_super "select count(*) from pg_trigger where tgrelid in ('audit.events'::regclass, 'audit.checkpoints'::regclass) and not tgisinternal")
[ "${r:-0}" -ge 2 ] && ok "append-only triggers on the audit tables ($r)" || bad "audit triggers (got $r)"
r=$(psql_super "select string_agg(case when rolsuper or rolcreaterole or rolcreatedb or rolbypassrls then 'privileged' else 'plain' end, ',') from pg_roles where rolname = 'migrator'")
[ "$r" = plain ] && ok "migrator role is not privileged" || bad "migrator privileges: $r"
if docker compose exec -T audit-sink node dist/apps/audit-sink/cli.js selfcheck >/dev/null 2>&1; then
  ok "audit-sink selfcheck: append, signed checkpoint, chain verifies"
else
  bad "audit-sink selfcheck (run it by hand to see the log)"
fi

echo "Keys (ADR-0024)"
r=$(curl -s http://127.0.0.1:8200/v1/sys/health 2>/dev/null)
[ -z "$r" ] && ok "vault is not published on the host" || bad "vault answered on the host"
expect_vault identity GET kv/data/jamo/deks/global 200 "" "identity can read the global wrapped data key"
expect_vault identity POST transit/sign/sig-audit-checkpoint 403 '{"input":"AA=="}' "identity cannot sign audit checkpoints"
expect_vault audit-sink GET kv/data/jamo/deks/global 403 "" "audit-sink cannot read data keys"
expect_vault audit-sink POST transit/decrypt/owner-global 403 '{"ciphertext":"vault:v1:AA=="}' "audit-sink cannot unwrap data keys"
expect_vault audit-sink GET transit/keys/sig-audit-checkpoint 200 "" "audit-sink can read the checkpoint public key"
expect_vault portfolio GET kv/data/jamo/deks/global 403 "" "portfolio cannot read the global wrapped data key"
expect_vault portfolio POST transit/decrypt/owner-global 403 '{"ciphertext":"vault:v1:AA=="}' "portfolio cannot unwrap the global key"
expect_vault portfolio POST transit/keys/owner-verify-zones 403 '{"type":"aes256-gcm96"}' "portfolio cannot create data keys"
expect_vault portfolio DELETE kv/metadata/jamo/deks/verify-zones 403 "" "portfolio cannot shred data keys"
expect_vault portfolio POST transit/encrypt/queue-mail 403 '{"plaintext":"AA=="}' "portfolio cannot use the mail queue key"
expect_vault identity POST transit/encrypt/queue-mail 200 '{"plaintext":"AA=="}' "identity can encrypt queued emails"
expect_vault identity POST transit/decrypt/queue-mail 403 '{"ciphertext":"vault:v1:AA=="}' "identity cannot decrypt queued emails"
expect_vault integrations POST transit/encrypt/queue-mail 403 '{"plaintext":"AA=="}' "integrations cannot encrypt queued emails"
expect_vault integrations GET kv/data/jamo/deks/global 403 "" "integrations cannot read data keys"
expect_vault integrations POST transit/decrypt/owner-global 403 '{"ciphertext":"vault:v1:AA=="}' "integrations cannot unwrap data keys"

echo "Service tokens and mail queue (ADR-0008, ADR-0026)"
# http_status <service> <url> [header] -> status of a POST made from inside <service>.
http_status() {
  docker compose exec -T "$1" node -e '
    const headers = { "content-type": "application/json" };
    if (process.argv[2]) headers["x-service-token"] = process.argv[2];
    fetch(process.argv[1], { method: "POST", headers, body: "{}", signal: AbortSignal.timeout(3000) })
      .then((r) => console.log(r.status), (e) => console.log(e.cause?.code ?? "error"));
  ' "$2" "${3:-}" 2>/dev/null | tr -d '\r'
}
r=$(http_status gateway http://172.31.2.11:3000/internal/sign-in)
[ "$r" = 401 ] && ok "identity refuses an internal call without a service token" || bad "identity without token (got $r)"
r=$(http_status gateway http://172.31.2.11:3000/internal/sign-in "st1.e30.AAAA")
[ "$r" = 401 ] && ok "identity refuses a forged service token" || bad "identity forged token (got $r)"
r=$(http_status identity http://172.31.6.14:3000/internal/events)
[ "$r" = 401 ] && ok "audit-sink refuses an event without a service token" || bad "audit-sink without token (got $r)"
r=$(http_status gateway http://172.31.2.12:3000/internal/accounts)
[ "$r" = 401 ] && ok "portfolio refuses an internal call without a service token" || bad "portfolio without token (got $r)"
r=$(http_status identity http://172.31.2.12:3000/internal/accounts)
[ "$r" = 401 ] && ok "portfolio refuses identity (not an allowed caller)" || bad "portfolio from identity (got $r)"
r=$(psql_super "select has_table_privilege('identity_svc','portfolio.accounts','SELECT')")
[ "$r" = f ] && ok "identity cannot read portfolio accounts" || bad "identity on portfolio.accounts (got $r)"
r=$(psql_super "select has_table_privilege('identity_svc','portfolio.transactions','SELECT')")
[ "$r" = f ] && ok "identity cannot read portfolio transactions" || bad "identity on portfolio.transactions (got $r)"
r=$(psql_super "select has_table_privilege('portfolio_svc','portfolio.transactions','SELECT,INSERT,UPDATE,DELETE')")
[ "$r" = t ] && ok "portfolio can use its transactions table" || bad "portfolio on portfolio.transactions (got $r)"
r=$(psql_super "select has_table_privilege('identity_svc','portfolio.fx_rates','SELECT')")
[ "$r" = f ] && ok "identity cannot read portfolio exchange rates" || bad "identity on portfolio.fx_rates (got $r)"
r=$(psql_super "select has_table_privilege('integrations_svc','portfolio.fx_rates','INSERT')")
[ "$r" = f ] && ok "integrations cannot write exchange rates yet (no provider in Phase 2)" || bad "integrations on portfolio.fx_rates (got $r)"
r=$(docker compose exec -T postgres psql -U postgres -d jamo -tAc "begin; insert into portfolio.fx_rates values ('KES', -1, 'fixture', now()); rollback;" 2>&1 || true)
echo "$r" | grep -q "violates check constraint" && ok "the database refuses a negative exchange rate" || bad "negative rate accepted ($r)"
r=$(psql_super "select has_table_privilege('identity_svc','portfolio.goals','SELECT')")
[ "$r" = f ] && ok "identity cannot read portfolio goals" || bad "identity on portfolio.goals (got $r)"
r=$(http_status portfolio http://172.31.6.14:3000/internal/events)
[ "$r" = 401 ] && ok "audit-sink refuses portfolio (not an allowed caller)" || bad "audit-sink from portfolio (got $r)"
r=$(psql_super "select has_table_privilege('identity_svc','queue.mail_outbox','SELECT') or has_table_privilege('identity_svc','queue.mail_outbox','DELETE')")
[ "$r" = f ] && ok "identity can only add to the mail queue, not read it" || bad "identity queue rights (got $r)"
r=$(psql_super "select has_table_privilege('integrations_svc','queue.mail_outbox','INSERT') or has_table_privilege('integrations_svc','queue.mail_outbox','UPDATE')")
[ "$r" = f ] && ok "integrations can only read and remove from the mail queue" || bad "integrations queue rights (got $r)"
r=$(psql_super "select has_schema_privilege('portfolio_svc','queue','USAGE') or has_schema_privilege('audit_svc','queue','USAGE')")
[ "$r" = f ] && ok "no other service can use the queue schema" || bad "queue schema usage (got $r)"
expect_closed identity 172.31.4.40 8025 "identity -> mailpit blocked"
expect_closed gateway 172.31.4.40 8025 "gateway -> mailpit blocked"

echo
echo "$PASS passed, $FAIL failed, $WARN warnings"
[ "$FAIL" -eq 0 ]
