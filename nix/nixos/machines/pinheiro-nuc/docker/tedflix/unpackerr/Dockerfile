# Unpackerr built from the v1.0.1 tag with queue-handling.patch, which:
# - stops it from re-extracting releases that Sonarr/Radarr won't import. Upstream's
#   24 h stale sweep (added in 0.16.0) also hits items that are still queued, so they
#   start over, forever.
# - logs the per-item queue state at debug level instead of on every tick.
# Go back to the published image once upstream's sweep skips queued items.
FROM golang:1.27-alpine AS builder
RUN apk add --no-cache patch

# Commit of the v1.0.1 tag
ADD https://github.com/Unpackerr/unpackerr.git#f58fab2935e90b65c61b3722fdbad394f71ee0dc /src
WORKDIR /src
COPY queue-handling.patch /
RUN patch -p1 < /queue-handling.patch

# The web UI is not built, it isn't used here.
RUN CGO_ENABLED=0 go build -trimpath -tags osusergo,netgo \
    -ldflags "-s -w -X golift.io/version.Version=1.0.1-patched" -o /unpackerr

FROM alpine:3.24
RUN apk add --no-cache ca-certificates tzdata
COPY --from=builder /unpackerr /unpackerr
ENTRYPOINT ["/unpackerr"]
