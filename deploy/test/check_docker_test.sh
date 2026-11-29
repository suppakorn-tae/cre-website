#!/bin/sh
# check-docker.sh: passes on a current Docker, stops on Engine 27 or Compose 2.31.
set -u
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../check-docker.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
mkdir "$work/bin"
cat >"$work/bin/docker" <<'STUB'
#!/bin/sh
case "$1" in
  version) echo "$STUB_ENGINE" ;;
  compose)
    [ "$STUB_COMPOSE" = fail ] && exit 1
    echo "$STUB_COMPOSE"
    ;;
esac
STUB
chmod +x "$work/bin/docker"

run() { # engine compose -> sets code and out
  out=$(PATH="$work/bin:$PATH" STUB_ENGINE=$1 STUB_COMPOSE=$2 sh "$script" 2>&1)
  code=$?
}
check() {
  name=$1
  shift
  if "$@"; then echo "ok   $name"; else
    echo "FAIL $name: exit $code: $out"
    fails=$((fails + 1))
  fi
}

run 29.8.1 5.5.1
check "current docker passes" [ "$code" = 0 ]
run 28.0.0 v2.32.0-desktop.1
check "the minimum passes (desktop compose suffix)" [ "$code" = 0 ]
run 27.4.0 v2.31.0-desktop.2
check "docker desktop 27.4 is refused" [ "$code" = 1 ]
says_update() { printf '%s' "$out" | grep -q "update Docker"; }
check "the message says to update" says_update
run 28.1.0 2.31.0
check "compose 2.31 is refused" [ "$code" = 1 ]
run 29.0.0 1.29.2
check "compose v1 is refused" [ "$code" = 1 ]
run 29.0.0 fail
check "a missing compose plugin is refused" [ "$code" = 1 ]
run 29.0.0 ""
check "an empty compose version is refused" [ "$code" = 1 ]

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
