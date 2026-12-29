# Dependency register

DESIGN.md §11.4 and ADR-0003. Every dependency that has
**native code**, **install scripts** or **network access** at run time is listed here, with
why it is needed and how it is contained. CI (`backend/scripts/ci/dependency-register.mts`)
fails if an installed package with an install script or native code has no row below.

Install scripts are **denied by default**: pnpm runs a package's scripts only if it is set to
`true` under `allowBuilds` in `backend/pnpm-workspace.yaml`, and that needs a row here first.

A trailing `*` in a name matches the per-platform builds of the same package.

## Backend

| Package | Scope | Native / scripts | Why it is needed | Containment |
| --- | --- | --- | --- | --- |
| `@parcel/watcher*` | Dev only (Jest watch mode) | Prebuilt native binary; install script **denied** | File watching for `jest --watch` | Never in the runtime image (`pnpm prune --prod`); install script not run |
| `@unrs/resolver-binding-*` | Dev only (Jest module resolution) | Prebuilt native binary (Rust, napi-rs) | Fast module resolution in Jest | Never in the runtime image; Rust implementation |
| `prisma` | Dev and build only (CLI) | Preinstall script **denied** | Generates the typed client from `prisma/schema.prisma` at build time | Never in the runtime image; migrations are plain SQL applied by our own runner (`src/db/migrate.ts`), not `prisma migrate` |
| `@prisma/engines` | Dev and build only (pulled in by `prisma`) | Postinstall script **denied** (it would download engine binaries) | None at run time: Prisma 7's TypeScript query compiler needs no Rust engine | Script not run, so nothing is downloaded; not in the runtime image |
| `@prisma/client`, `@prisma/adapter-pg` | Runtime (identity, audit-sink, integrations) | None | Typed, parameterised database access (AGENTS.md: parameterised queries only) | Connects only to Postgres on the `data` network, as a per-service database role |
| `pg` | Runtime (through `@prisma/adapter-pg`) | None (pure JavaScript; `pg-native` is not installed) | PostgreSQL wire protocol | Network access to Postgres only; 5-second statement timeout, 5 connections per service |
| `@redis/client` | Runtime (gateway, identity) | None (pure JavaScript) | Nonces and rate limits at the edge; sign-up progress and sign-in failure counts in identity (ADR-0020, ADR-0026) | Network access to its own Redis only (gateway: `edge-redis`; identity: `redis`), as a per-service ACL user; no offline queue, 1-second command timeout, any failure denies |

Runtime images are scanned by Trivy in the `System` check; an SBOM is attached to release builds once a release pipeline exists.

## iOS

No third-party packages. Apple frameworks only (DESIGN.md §9.6: no third-party analytics or
advertising SDKs).

## Infrastructure images

| Image | Pinned by | Network access | Notes |
| --- | --- | --- | --- |
| `node:26-alpine` | Digest | Through zones only | Base for every backend service; npm and corepack removed from the runtime image; busybox patched at build from Alpine's signed repository (CVE-2026-124747) until the base image includes the fix |
| `postgres:18-alpine` | Digest | `data` network only | |
| `redis:8-alpine` | Digest | `data` network only | ACL users per service |
| `hashicorp/vault:2.2.2` | Digest | `data` network only | File storage; initialised and unsealed by the one-shot `vault-init` service (ADR-0024) |
| `axllent/mailpit:v1.34.1` | Digest | `integration` network (from integrations only) and `devtools`; web page on `127.0.0.1:8025` | **Development only.** Catches every email so nothing leaves the machine (ADR-0026). Runs as an unprivileged user with a read-only filesystem; keeps at most 200 messages in memory |
| Smokescreen v1.0.1 (with `golang.org/x/net` v0.64.0 for CVE-2026-97044; built from source on `golang:1-alpine`, runs on `alpine:3`) | Release tag + base digests | The only container with a route out | ADR-0009 |
