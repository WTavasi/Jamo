# ADR-0024, manual-accounts threat model: portfolio encrypts and decrypts account fields with
# each user's data key, which identity created at sign-up. Portfolio may only read the
# wrapped key and unwrap it: it cannot create, rotate, delete or export keys, and it never
# touches the global key (lookup hashes belong to identity). The more specific deny wins.
path "kv/data/jamo/deks/*"           { capabilities = ["read"] }
path "transit/decrypt/owner-*"       { capabilities = ["update"] }
path "kv/data/jamo/deks/global"      { capabilities = ["deny"] }
path "transit/decrypt/owner-global"  { capabilities = ["deny"] }
