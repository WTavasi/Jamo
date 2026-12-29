# syntax=docker/dockerfile:1
# One image for every backend service; compose chooses the entry point per zone (ADR-0008).

FROM node:26-alpine@sha256:454d0b047f8c94058fee4e5c4c05c6ff84eb61989321c334cbb6f343f295a9eb AS build
WORKDIR /app
RUN npm install --global --ignore-scripts pnpm@12.8.1
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml ./
RUN pnpm install --frozen-lockfile
COPY tsconfig.json tsconfig.build.json ./
COPY prisma ./prisma
COPY src ./src
COPY config ./config
RUN pnpm build && pnpm prune --prod --ignore-scripts

FROM node:26-alpine@sha256:454d0b047f8c94058fee4e5c4c05c6ff84eb61989321c334cbb6f343f295a9eb
ENV NODE_ENV=production
# CVE-2026-124747 (busybox wget): the base image does not ship the fix yet. The minimum versions
# make the build fail if the fix is missing. Remove once the pinned base image includes it.
RUN apk add --no-cache 'busybox>=1.38.0-r12' 'busybox-binsh>=1.38.0-r12' 'ssl_client>=1.38.0-r12'
# No package managers in the runtime image.
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
    /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /opt/yarn* /usr/local/bin/yarn /usr/local/bin/yarnpkg
WORKDIR /app
COPY --from=build /app/package.json ./
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
COPY --from=build /app/config ./config
# ADR-0024: SQL migrations, applied by the one-shot `migrate` service (dist/db/migrate.js).
COPY --from=build /app/prisma/migrations ./prisma/migrations
USER node
HEALTHCHECK --interval=10s --timeout=3s --start-period=10s --retries=3 CMD ["node", "dist/common/health/probe.js"]
ENTRYPOINT ["node", "--disable-proto=throw"]
