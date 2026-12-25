# Latchkey's browser container: the Linux program and Chromium, paired with the relay as a machine
# of its own (docs/design/linux-browser.md). Built from the repository's root:
#   docker build -f linux/browser/Dockerfile .
# Chromium's sandbox stays on, which needs the seccomp profile beside this file when it runs.
# Base images are pinned by digest (Dependabot proposes updates); Chromium is Debian's newest at
# each build, and browser-image.yml builds every week for its security fixes.
FROM --platform=$BUILDPLATFORM golang:1.27.5@sha256:3e9fdd830830e9c6005d172aefd8a14aa1fd193c9975c6cb244b7810173f6d1a AS build
ARG TARGETOS TARGETARCH
WORKDIR /src
COPY relay/ relay/
COPY linux/ linux/
ARG VERSION=dev
RUN cd linux && CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -ldflags "-s -w -X main.version=${VERSION}" -o /out/latchkey ./cmd/latchkey

FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
# tini ends what Chromium's processes leave behind; the fonts are for screenshots.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates chromium fonts-liberation fonts-noto-color-emoji tini \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --uid 1000 latchkey
COPY --from=build /out/latchkey /usr/local/bin/latchkey
USER latchkey
RUN mkdir -p /home/latchkey/.config /home/latchkey/.local/share
# The pairing, the signed-in sessions and the activity log.
VOLUME /home/latchkey
ENTRYPOINT ["tini", "--", "latchkey", "browser"]
