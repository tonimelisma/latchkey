# A Debian server for Latchkey's Linux tests (spec 010): systemd as PID 1, sudo, and Go
# for the tests that need a real Linux. Two users: sam, with passwordless sudo, as most servers'
# owners set it up, and pw, whose sudo asks for a password.
# Debian's slim image with only Go's own folder beside it: Go's Debian image also brings a C
# compiler and headers that no test needs (ADR 0259).
FROM golang:1.27-alpine AS go

FROM debian:bookworm-slim
COPY --from=go /usr/local/go /usr/local/go
ENV PATH=/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

RUN apt-get update \
 && apt-get install -y --no-install-recommends systemd systemd-sysv dbus sudo curl procps ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && systemctl mask getty@.service console-getty.service systemd-firstboot.service systemd-remount-fs.service \
 && useradd -m -s /bin/bash sam \
 && echo 'sam ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/sam \
 && useradd -m -s /bin/bash pw \
 && echo 'pw:not-a-real-password' | chpasswd \
 && echo 'pw ALL=(ALL) ALL' > /etc/sudoers.d/pw \
 && chmod 440 /etc/sudoers.d/sam /etc/sudoers.d/pw

ENV container=docker
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
