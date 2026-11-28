#!/bin/sh
# Network segregation in the compose files (ISO/IEC 27001:2022 Annex A 8.20,
# 8.22). POSIX sh, needs `docker compose` and jq:
#   sh deploy/test/compose_test.sh
# It renders the stacks with `docker compose config` (no container starts) and
# checks the rules in the architecture decisions, "Networking & routing":
# only Caddy publishes ports (80 and 443) and sits on public-net, private-net
# is internal, only api and backup reach egress-net, and no service runs
# privileged or on the host network. Without docker it skips, except in CI.
set -u
here=$(cd "$(dirname "$0")" && pwd)
compose="$here/../compose"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

if ! docker compose version >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  if [ -n "${CI:-}" ]; then
    echo "FAIL docker compose and jq are needed in CI"
    exit 1
  fi
  echo "skip docker compose or jq not found"
  exit 0
fi

# A complete production env file, as in deploy/backup/test/deploy_test.sh.
prod_env="$work/prod.env"
env INIT_IMAGE_REGISTRY=ghcr.io/acme/cre \
  INIT_IMAGE_TAG=0123456789abcdef0123456789abcdef01234567 \
  INIT_ACME_EMAIL=ops@example.com INIT_GOOGLE_CLIENT_ID=id.apps.googleusercontent.com \
  INIT_GOOGLE_CLIENT_SECRET=gs INIT_SMTP_USER=u INIT_SMTP_PASSWORD=p \
  INIT_BACKUP_S3_ENDPOINT=https://s3.example.net INIT_BACKUP_S3_REGION=eu \
  INIT_BACKUP_S3_BUCKET=b INIT_BACKUP_LOCK_S3_BUCKET=l INIT_BACKUP_S3_KEY=k \
  INIT_BACKUP_S3_SECRET=s bash "$here/../init-env.sh" --non-interactive \
  --output "$prod_env" >/dev/null 2>&1 || {
  echo "FAIL could not generate the production env file"
  exit 1
}
zero=sha256:0000000000000000000000000000000000000000000000000000000000000000
for s in API WORKER MIGRATE WEB; do echo "IMAGE_DIGEST_$s=$zero"; done >>"$prod_env"

# render <name> <profiles> <env file> <compose files...>: writes $work/<name>.json
render() {
  name=$1 profiles=$2 env_file=$3
  shift 3
  files=
  for f in "$@"; do files="$files -f $compose/$f"; done
  # shellcheck disable=SC2086
  if (cd "$compose" && COMPOSE_PROFILES=$profiles docker compose -p cre \
    --env-file "$env_file" $files config --format json) >"$work/$name.json" 2>"$work/$name.err"; then
    ok "$name renders"
  else
    fail "$name does not render: $(head -n 3 "$work/$name.err")"
  fi
}

# eq <name> <jq filter> <expected>: the filter's raw output equals expected.
eq() {
  got=$(jq -r "$2" "$work/$stack.json" 2>&1)
  if [ "$got" = "$3" ]; then ok "$stack: $1"; else fail "$stack: $1: want '$3', got '$got'"; fi
}

# on <network>: names of the services attached to it, sorted, comma-joined.
on() {
  printf '[.services | to_entries[] | select(.value.networks // {} | has("%s")) | .key] | sort | join(",")' "$1"
}

check_stack() {
  stack=$1 egress=$2
  eq "only caddy publishes ports" \
    '[.services | to_entries[] | select((.value.ports // []) | length > 0) | .key] | join(",")' caddy
  eq "caddy publishes 80 and 443 only" \
    '[.services.caddy.ports[] | .published] | sort | join(",")' 443,80
  eq "private-net is internal" '.networks["private-net"].internal // false' true
  eq "only caddy is on public-net" "$(on public-net)" caddy
  eq "only $egress on egress-net" "$(on egress-net)" "$egress"
  eq "every service is on private-net" \
    '[.services | to_entries[] | select((.value.networks // {} | has("private-net")) | not) | .key] | join(",")' ""
  eq "no host network" \
    '[.services | to_entries[] | select(.value.network_mode != null) | .key] | join(",")' ""
  eq "no privileged service" \
    '[.services | to_entries[] | select(.value.privileged == true) | .key] | join(",")' ""
}

render prod backup "$prod_env" compose.yaml compose.backup.yaml compose.prod.yaml
[ -s "$work/prod.json" ] && check_stack prod api,backup

render prod-nobackup "" "$prod_env" compose.yaml compose.backup.yaml compose.prod.yaml
[ -s "$work/prod-nobackup.json" ] && check_stack prod-nobackup api

render dev dev "$compose/.env.example" compose.yaml
[ -s "$work/dev.json" ] && check_stack dev api

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
