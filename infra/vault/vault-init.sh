#!/bin/sh
# ADR-0024: initialise (first run), unseal (every run) and configure the development Vault.
# Idempotent. Runs as the one-shot `vault-init` service before any service that uses Vault.
#   /vault/init   (volume, this container only)  unseal key and root token. DEVELOPMENT ONLY.
#   /vault/creds  (volume) one folder per service with its AppRole role_id and secret_id;
#                 each service mounts only its own folder, read-only.
set -eu
export VAULT_ADDR=http://172.31.3.22:8200
INIT=/vault/init/init.json
SERVICES="identity portfolio audit-sink integrations"

if [ ! -s "$INIT" ]; then
  echo "vault-init: initialising"
  umask 077
  vault operator init -key-shares=1 -key-threshold=1 -format=json > "$INIT.tmp"
  mv "$INIT.tmp" "$INIT"
fi

json() { sed -n "s/.*\"$1\": *\"\{0,1\}\([^\",]*\)\"\{0,1\}.*/\1/p" "$INIT" | head -n 1; }
unseal_key=$(tr -d '\n ' < "$INIT" | sed -n 's/.*"unseal_keys_b64":\["\([^"]*\)".*/\1/p')
root_token=$(json root_token)

if vault status >/dev/null 2>&1; then :; else
  echo "vault-init: unsealing"
  vault operator unseal "$unseal_key" >/dev/null
fi
export VAULT_TOKEN="$root_token"

vault secrets list | grep -q '^transit/' || vault secrets enable transit >/dev/null
vault secrets list | grep -q '^kv/' || vault secrets enable -path=kv -version=2 kv >/dev/null
vault auth list | grep -q '^approle/' || vault auth enable approle >/dev/null

# Audit checkpoint signing key (ADR-0011). The private key never leaves Vault.
vault read transit/keys/sig-audit-checkpoint >/dev/null 2>&1 \
  || vault write -f transit/keys/sig-audit-checkpoint type=ed25519 >/dev/null

# Mail queue key (ADR-0026): identity may only encrypt with it, integrations only decrypt.
vault read transit/keys/queue-mail >/dev/null 2>&1 \
  || vault write -f transit/keys/queue-mail type=aes256-gcm96 >/dev/null

# Global data key for lookup hashes (email, session tokens, recovery codes).
if ! vault kv get kv/jamo/deks/global >/dev/null 2>&1; then
  vault write -f transit/keys/owner-global type=aes256-gcm96 >/dev/null
  wrapped=$(vault write -field=ciphertext -f transit/datakey/wrapped/owner-global bits=256)
  vault kv put -cas=0 kv/jamo/deks/global wrapped="$wrapped" >/dev/null
fi

for svc in $SERVICES; do
  vault policy write "$svc" "/vault/policies/$svc.hcl" >/dev/null
  vault write "auth/approle/role/$svc" token_policies="$svc" token_ttl=1h token_max_ttl=4h \
    secret_id_ttl=0 secret_id_num_uses=0 token_no_default_policy=true >/dev/null
  dir="/vault/creds/$svc"
  if [ ! -s "$dir/secret_id" ]; then
    mkdir -p "$dir"
    vault read -field=role_id "auth/approle/role/$svc/role-id" > "$dir/role_id"
    vault write -f -field=secret_id "auth/approle/role/$svc/secret-id" > "$dir/secret_id"
    chmod 0444 "$dir/role_id" "$dir/secret_id"
    chmod 0555 "$dir"
  fi
done
echo "vault-init: ready"
