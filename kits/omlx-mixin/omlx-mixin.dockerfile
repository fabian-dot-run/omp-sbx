# syntax=docker/dockerfile:1.7
# A bare `FROM scratch` + COPY auto-creates /opt/omp-sbx/extensions as a new,
# root-owned directory entry - which then *replaces* the workload's existing
# agent-owned one when the kits are merged (mixins overlay the base's
# directory entries at the paths they name, owner included), locking the
# agent user out of the path it needs to read. Building in a real stage first
# and chmod'ing explicitly avoids shipping that directory entry at all.
FROM debian:trixie-slim AS build
COPY omlx-provider.ts /out/opt/omp-sbx/extensions/omlx-provider.ts
RUN chmod -R a+rX /out

FROM scratch
COPY --from=build /out/ /
