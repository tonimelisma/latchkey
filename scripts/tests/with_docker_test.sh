#!/bin/sh
# Tests script/with-docker with stand-ins for Colima and Docker: commands side by side share one
# machine, which the last of them clears of stale images and stops. Run: scripts/tests/with_docker_test.sh. Only on a Mac:
# elsewhere with-docker starts nothing.
set -u
[ "$(uname)" = Darwin ] || { echo "ok   (skipped: not a Mac)"; exit 0; }
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
is() { if [ "$2" = "$3" ]; then printf 'ok   %s\n' "$1"; else printf "FAIL %s: got '%s', want '%s'\n" "$1" "$2" "$3"; fails=$((fails + 1)); fi; }
mkdir "$work/bin" "$work/home"
up=$work/up
calls=$work/calls
# Docker answers only on Colima's own socket, and only while the machine is up.
cat >"$work/bin/docker" <<EOS
#!/bin/sh
[ -n "\${DOCKER_HOST:-}" ] && [ -e "$up" ] || exit 1
[ "\$1" != system ] || echo "\$2" >>"$calls"
EOS
cat >"$work/bin/colima" <<EOS
#!/bin/sh
case \$1 in
  start) echo start >>"$calls"; echo "\$*" >"$work/size"; sleep 0.3; [ -z "\${BROKEN:-}" ] || exit 1; : >"$up" ;;
  stop) echo stop >>"$calls"; rm -f "$up" ;;
esac
EOS
printf '#!/bin/sh\n' >"$work/bin/docker-buildx"
printf '#!/bin/sh\necho /none\n' >"$work/bin/brew"
chmod +x "$work/bin/"*
run() { env -u DOCKER_HOST HOME="$work/home" PATH="$work/bin:$PATH" "$root/script/with-docker" "$@"; }
said() { tr '\n' ' ' <"$calls"; : >"$calls"; }
: >"$calls"

run sh -c "[ -e $up ] && sleep 0.2 && [ -e $up ]" & a=$!
run sh -c "[ -e $up ] && sleep 1.5 && [ -e $up ]" & b=$!
wait $a; is "the first command has Docker throughout" $? 0
wait $b; is "so has the one that ends later" $? 0
is "they share one machine, stopped once" "$(said)" "start prune stop "

is "the machine is small" "$(grep -oE -- '--(memory|disk) [0-9]+' "$work/size" | tr '\n' ' ')" "--memory 3 --disk 10 "

run sh -c 'exit 7'
is "the command's own exit code is passed on" $? 7
said >/dev/null
(export BROKEN=1; run touch "$work/ran" 2>/dev/null)
is "a machine that doesn't start is an error" $? 1
is "and the command isn't run" "$(ls "$work/ran" 2>/dev/null)" ""
said >/dev/null

: >"$up"
run true
is "a machine that was running already is left running" "$(said)" ""
rm -f "$up"

: >"$work/home/Library/Caches/latchkey-with-docker/users/999999"
run true
is "a command that was killed doesn't keep it running" "$(said)" "start prune stop "
[ "$fails" = 0 ]
