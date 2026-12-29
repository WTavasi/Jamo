# ADR-0009: Stripe Smokescreen, built from a pinned release.
FROM golang:1-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS build
ENV CGO_ENABLED=0 GOFLAGS=-trimpath
# Smokescreen v1.0.1 is the latest release but pins golang.org/x/net v0.62.0 (CVE-2026-97044), so
# it is built with the fixed version. Go checks both against its public checksum database.
# Go back to `go install github.com/stripe/smokescreen@…` once a release includes the fix.
WORKDIR /src
RUN go mod init jamo.local/egress-proxy \
    && go get github.com/stripe/smokescreen@v1.0.1 golang.org/x/net@v0.64.0 \
    && go build -o /go/bin/smokescreen github.com/stripe/smokescreen

FROM alpine:3@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
# CVE-2026-124747 (busybox wget): the base image does not ship the fix yet. The minimum versions
# make the build fail if the fix is missing. Remove once the pinned base image includes it.
RUN apk add --no-cache 'busybox>=1.38.0-r12' 'busybox-binsh>=1.38.0-r12' 'ssl_client>=1.38.0-r12'
RUN addgroup -S smokescreen && adduser -S -G smokescreen smokescreen
COPY --from=build /go/bin/smokescreen /usr/local/bin/smokescreen
USER smokescreen
# Image-level liveness only; docker-compose.yml overrides it with a port check on the zone address.
HEALTHCHECK --interval=10s --timeout=3s --retries=3 CMD ["pidof", "smokescreen"]
ENTRYPOINT ["/usr/local/bin/smokescreen"]
