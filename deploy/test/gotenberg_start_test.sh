#!/bin/sh
# deploy/compose/init/gotenberg-start.sh sets Gotenberg's render limit
# (--api-timeout, default 90s) and refuses a value that is not a positive
# duration. POSIX sh, no docker: a fake `gotenberg` prints its arguments.
#   sh deploy/test/gotenberg_start_test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
start="$here/../compose/init/gotenberg-start.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

mkdir -p "$work/bin" "$work/keys"
printf 'secret\n' >"$work/keys/password"
cat >"$work/bin/gotenberg" <<'FAKE'
#!/bin/sh
echo "ARGS: $*"
FAKE
chmod +x "$work/bin/gotenberg"

run() { # run <timeout or "unset">
  if [ "$1" = unset ]; then
    env -u GOTENBERG_API_TIMEOUT PATH="$work/bin:$PATH" GOTENBERG_KEYS_DIR="$work/keys" sh "$start"
  else
    env PATH="$work/bin:$PATH" GOTENBERG_KEYS_DIR="$work/keys" GOTENBERG_API_TIMEOUT="$1" sh "$start"
  fi
}

if run unset >"$work/out" 2>&1 && grep -qF -- "--api-timeout 90s" "$work/out"; then
  ok "default render limit is 90s"
else
  fail "default render limit is 90s: $(cat "$work/out")"
fi

for v in 2m 1m30s 150s 1.5m 500ms; do
  if run "$v" >"$work/out" 2>&1 && grep -qF -- "--api-timeout $v" "$work/out"; then
    ok "passes --api-timeout $v"
  else
    fail "passes --api-timeout $v: $(cat "$work/out")"
  fi
done

# An empty value falls back to the default, as in compose.
if run "" >"$work/out" 2>&1 && grep -qF -- "--api-timeout 90s" "$work/out"; then
  ok "empty value uses the default"
else
  fail "empty value uses the default: $(cat "$work/out")"
fi

for v in soon 90 s -5s 0s 0m 1x 90s\;ls "90s 2m"; do
  if run "$v" >"$work/out" 2>&1; then
    fail "rejects GOTENBERG_API_TIMEOUT=$v"
  elif grep -q "GOTENBERG_API_TIMEOUT" "$work/out" && ! grep -q "^ARGS" "$work/out"; then
    ok "rejects GOTENBERG_API_TIMEOUT=$v"
  else
    fail "rejects GOTENBERG_API_TIMEOUT=$v without a clear message: $(cat "$work/out")"
  fi
done

# Chromium starts at boot, with a start limit that fits a slow host.
if run unset >"$work/out" 2>&1 && grep -qF -- "--chromium-auto-start --chromium-start-timeout 90s --api-start-timeout 120s" "$work/out"; then
  ok "chromium starts at boot; 90s chromium and 120s api start limits"
else
  fail "chromium starts at boot; 90s chromium and 120s api start limits: $(cat "$work/out")"
fi
if env PATH="$work/bin:$PATH" GOTENBERG_KEYS_DIR="$work/keys" GOTENBERG_CHROMIUM_START_TIMEOUT=2m sh "$start" >"$work/out" 2>&1 &&
  grep -qF -- "--chromium-start-timeout 2m" "$work/out"; then
  ok "passes --chromium-start-timeout 2m"
else
  fail "passes --chromium-start-timeout 2m: $(cat "$work/out")"
fi
for v in soon 0s "2m;ls"; do
  if env PATH="$work/bin:$PATH" GOTENBERG_KEYS_DIR="$work/keys" GOTENBERG_CHROMIUM_START_TIMEOUT="$v" sh "$start" >"$work/out" 2>&1; then
    fail "rejects GOTENBERG_CHROMIUM_START_TIMEOUT=$v"
  elif grep -q "GOTENBERG_CHROMIUM_START_TIMEOUT" "$work/out" && ! grep -q "^ARGS" "$work/out"; then
    ok "rejects GOTENBERG_CHROMIUM_START_TIMEOUT=$v"
  else
    fail "rejects GOTENBERG_CHROMIUM_START_TIMEOUT=$v without a clear message: $(cat "$work/out")"
  fi
done

for v in soon 0s "2m;ls"; do
  if env PATH="$work/bin:$PATH" GOTENBERG_KEYS_DIR="$work/keys" GOTENBERG_API_START_TIMEOUT="$v" sh "$start" >"$work/out" 2>&1; then
    fail "rejects GOTENBERG_API_START_TIMEOUT=$v"
  elif grep -q "GOTENBERG_API_START_TIMEOUT" "$work/out" && ! grep -q "^ARGS" "$work/out"; then
    ok "rejects GOTENBERG_API_START_TIMEOUT=$v"
  else
    fail "rejects GOTENBERG_API_START_TIMEOUT=$v without a clear message: $(cat "$work/out")"
  fi
done

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
