#!/bin/sh
# Runs the Linux program's tests on a real Linux with systemd (make test-linux): the unit tests as
# root, then as the owner (sam) inside a systemd service with its own delegated control group,
# as the real service runs, and the sudo-prompt test as a user whose sudo asks for a password.
# Removes its container afterwards.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
name=latchkey-linux-test-$$
image=latchkey-linux-test

docker build -q -t "$image" "$here" >/dev/null
# Where the computer has cgroup v1 too (a cloud session's), v2 is in a folder of its own. Docker's own
# machine is asked, not this computer: on a Mac they are two.
groups=/sys/fs/cgroup
if [ "$(docker info --format '{{.CgroupVersion}}')" = 1 ]; then groups=/sys/fs/cgroup/unified; fi
docker run -d --name "$name" --privileged --cgroupns=host -v "$groups:/sys/fs/cgroup:rw" \
  --tmpfs /tmp:exec "$image" >/dev/null
trap 'docker rm -f "$name" >/dev/null 2>&1 || true' EXIT INT TERM

i=0
until docker exec "$name" systemctl is-system-running 2>/dev/null | grep -Eq 'running|degraded'; do
  i=$((i + 1))
  [ "$i" -lt 60 ] || { echo "systemd didn't start in the container" >&2; exit 1; }
  sleep 1
done

# Where the web is reached through a proxy with a certificate of its own (a cloud session), Go in the
# container must trust what this computer trusts.
if [ -n "${SSL_CERT_FILE:-}" ]; then
  docker exec -i "$name" tee /etc/ssl/certs/ca-certificates.crt <"$SSL_CERT_FILE" >/dev/null
fi

# Each user tests a copy of the source, with its own Go caches. It is sent in, not mounted: Colima's
# machine sees only the home folder, and script/release tests a checkout outside it.
as_user() { # user, then the command
  u=$1; shift
  docker exec "$name" systemd-run --quiet --wait --pipe --collect --uid="$u" -p Delegate=yes \
    -E HOME="/home/$u" -E GOCACHE="/home/$u/.cache/go-build" -E GOMODCACHE="/home/$u/go/pkg/mod" \
    -E GOFLAGS=-mod=mod -E PATH=/usr/local/go/bin:/usr/bin:/bin -E LATCHKEY_TEST_CGROUP=1 "$@"
}
docker exec "$name" mkdir /src
COPYFILE_DISABLE=1 tar -C "$repo" -cf - linux relay fixtures | docker exec -i "$name" tar -C /src -xf -
docker exec "$name" sh -c 'for u in sam pw; do rm -rf /home/$u/src; cp -r /src /home/$u/src; chown -R $u:$u /home/$u/src; done'

echo "• unit tests as sam, in a service with its own control group"
# Shell's start kills what an earlier run left in the service's control group. These packages start one each and
# share the group here, so they run one after the other, or one kills another's commands.
as_user sam /bin/sh -c 'cd ~/src/linux && one="./cmd/latchkey ./internal/agent ./internal/shell" &&
  go test -count=1 $(go list ./... | grep -v -e /cmd/latchkey$ -e /internal/agent$ -e /internal/shell$) &&
  go test -count=1 -p 1 $one'
echo "• the sudo prompt test as a user whose sudo asks for a password"
docker exec "$name" systemd-run --quiet --wait --pipe --collect --uid=pw -p Delegate=yes \
  -E HOME=/home/pw -E GOCACHE=/home/pw/.cache/go-build -E GOMODCACHE=/home/pw/go/pkg/mod -E GOFLAGS=-mod=mod \
  -E PATH=/usr/local/go/bin:/usr/bin:/bin -E LATCHKEY_TEST_SUDO_PROMPT=1 \
  /bin/sh -c 'cd ~/src/linux && go test -count=1 -run TestSudo -v ./internal/shell/ | grep -E "^(---|ok|FAIL)"'
echo "PASS: the Linux tests passed on Debian with systemd"
