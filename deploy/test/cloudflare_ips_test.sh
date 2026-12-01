#!/bin/sh
# Single-quoted sh -c scripts expand their own variables:
# shellcheck disable=SC2016
# Tests for deploy/cloudflare-ips.sh (IO-245). POSIX sh, no network: the
# lists are local files (CF_IPS_V4_URL, CF_IPS_V6_URL).
#   sh deploy/test/cloudflare_ips_test.sh
# The committed ranges are not compared with Cloudflare here (that needs the
# network): run deploy/cloudflare-ips.sh --check before a release.
set -u
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../cloudflare-ips.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}
t() { # t <name> <command...>
  name=$1
  shift
  if "$@"; then ok "$name"; else fail "$name"; fi
}

# No newline at the end of the last line, as Cloudflare's lists have it.
printf '173.245.48.0/20\n103.21.244.0/22\n103.22.200.0/22\n103.31.4.0/22\n141.101.64.0/18\n108.162.192.0/18' >"$work/v4"
printf '2400:cb00::/32\n2606:4700::/32\n2c0f:f248::/32' >"$work/v6"
target=$work/out.caddy

run() { # run <extra env...> -- <args...>: sets out and code
  envs=
  while [ "$1" != -- ]; do
    envs="$envs $1"
    shift
  done
  shift
  # shellcheck disable=SC2086
  out=$(env CF_IPS_FILE="$target" CF_IPS_V4_URL="file://$work/v4" CF_IPS_V6_URL="file://$work/v6" $envs sh "$script" "$@" 2>&1)
  code=$?
}

# A first run writes the file.
run --
t "first run writes the file" [ "$code" = 0 ] && [ -f "$target" ]
t "the file is one trusted_proxies list" [ "$(grep -c '^trusted_proxies static' "$target")" = 1 ]
t "every range is in it, IPv4 and IPv6" sh -c 'for r in 173.245.48.0/20 108.162.192.0/18 2400:cb00::/32 2c0f:f248::/32; do grep -q "$r" "$1" || exit 1; done' _ "$target"
t "the last line is a range without a backslash" sh -c 'tail -n 1 "$1" | grep -qx "[[:space:]]2c0f:f248::/32"' _ "$target"
t "a range at the end of the IPv4 list does not run into the IPv6 list" sh -c '! grep -q "/[0-9]*[0-9a-f]*:" "$1"' _ "$target"
t "every line of the list but the last ends with a backslash" sh -c 'body=$(grep -v "^#" "$1"); [ "$(printf "%s\n" "$body" | grep -c "\\\\$")" = "$(( $(printf "%s\n" "$body" | wc -l) - 1 ))" ]' _ "$target"

# Unchanged lists: nothing to do, --check passes.
run --
t "second run: up to date" [ "$code" = 0 ] && printf '%s' "$out" | grep -q "up to date"
run -- --check
t "--check passes when current" [ "$code" = 0 ]

# A changed list: --check fails and changes nothing; a plain run shows the diff and updates.
printf '\n198.41.128.0/17' >>"$work/v4"
cp "$target" "$work/before"
run -- --check
t "--check fails on a stale file" [ "$code" = 1 ]
t "--check names the script to run" printf '%s' "$out" | grep -q "deploy/cloudflare-ips.sh"
t "--check shows the added range" printf '%s' "$out" | grep -q '^+.*198.41.128.0/17'
t "--check changes nothing" cmp -s "$target" "$work/before"
run --
t "a plain run updates the file" [ "$code" = 0 ] && grep -q '198.41.128.0/17' "$target"
t "a plain run shows the diff" printf '%s' "$out" | grep -q '^+.*198.41.128.0/17'
run -- --check
t "--check passes after the update" [ "$code" = 0 ]

# Bad answers never reach the file.
cp "$target" "$work/before"
printf '<html>Error 1015</html>' >"$work/v4"
run --
t "an error page is refused" [ "$code" = 1 ] && printf '%s' "$out" | grep -q "not a CIDR range"
t "an error page leaves the file as it was" cmp -s "$target" "$work/before"
: >"$work/v4"
run --
t "an empty list is refused" [ "$code" = 1 ] && printf '%s' "$out" | grep -q "empty"
printf '1.2.3.0/24\n' >"$work/v4"
run --
t "a list of one range is refused" [ "$code" = 1 ] && printf '%s' "$out" | grep -q "short"
printf '173.245.48.0/20\n103.21.244.0/22\n103.22.200.0/22\n103.31.4.0/22\n141.101.64.0/18\n' >"$work/v4"
printf '1.2.3.0/24\n' >"$work/v6"
run --
t "an IPv6 list without IPv6 is refused" [ "$code" = 1 ]
run "CF_IPS_V4_URL=file://$work/missing" -- 
t "an unreachable list is refused" [ "$code" = 1 ] && printf '%s' "$out" | grep -q "cannot fetch"
run -- --nope
t "an unknown argument is refused" [ "$code" = 1 ]

if [ "$fails" -ne 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
