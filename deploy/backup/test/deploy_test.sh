#!/bin/sh
# Tests for the image pinning in deploy.sh (IO-245). POSIX sh, no docker:
# a stub `docker` on PATH answers digests and records compose calls.
#   sh deploy/backup/test/deploy_test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
ds="$here/../deploy.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

mkdir "$work/bin"
cat >"$work/bin/docker" <<'EOF'
#!/bin/sh
# Digest = sha256 of "<ref><STUB_SALT>"; STUB_SALT moves a tag.
dig() { printf 'sha256:%s' "$(printf '%s%s' "$1" "${STUB_SALT:-}" | sha256sum | cut -c1-64)"; }
case "$1" in
  buildx)
    [ -z "${STUB_NO_BUILDX:-}" ] || exit 1
    ref=$6
    case "$ref" in *"${STUB_MISSING:-@none@}"*) exit 1 ;; esac
    printf '"%s"\n' "$(dig "$ref")"
    ;;
  pull)
    case "$3" in *"${STUB_MISSING:-@none@}"*) exit 1 ;; esac
    ;;
  image) printf '%s@%s\n' "${5%:*}" "$(dig "$5")" ;;
  version) echo "${STUB_ENGINE:-29.0.0}" ;;
  info) echo "  EnableUserlandProxy: ${STUB_USERLAND_PROXY:-false}" ;;
  compose)
    if [ "$2" = version ]; then echo "${STUB_COMPOSE:-2.40.0}"; exit 0; fi
    echo "compose $* api=${IMAGE_DIGEST_API:-} web=${IMAGE_DIGEST_WEB:-}" >>"$DOCKER_LOG"
    echo "api=${CRE_REV_API:-} worker=${CRE_REV_WORKER:-} db=${CRE_REV_DB:-} rustfs=${CRE_REV_RUSTFS:-} dbpull=${DB_PULL_POLICY:-}" >"$DOCKER_LOG.rev"
    ;;
esac
EOF
chmod +x "$work/bin/docker"

reg=ghcr.io/acme/cre
sha=0123456789abcdef0123456789abcdef01234567
digest() { printf 'sha256:%s' "$(printf '%s%s' "$1" "${2:-}" | sha256sum | cut -c1-64)"; }

# A complete .env.prod from init-env.sh; each run appends its own lines,
# which win because the later assignment overrides the earlier one.
base="$work/base.env"
env INIT_IMAGE_REGISTRY=ghcr.io/acme/cre INIT_IMAGE_TAG=$sha \
  INIT_ACME_EMAIL=ops@example.com INIT_GOOGLE_CLIENT_ID=id.apps.googleusercontent.com \
  INIT_GOOGLE_CLIENT_SECRET=gs INIT_SMTP_USER=u INIT_SMTP_PASSWORD=p \
  INIT_BACKUP_S3_ENDPOINT=https://s3.example.net INIT_BACKUP_S3_REGION=eu \
  INIT_BACKUP_S3_BUCKET=b INIT_BACKUP_LOCK_S3_BUCKET=l INIT_BACKUP_S3_KEY=k \
  INIT_BACKUP_S3_SECRET=s bash "$here/../../init-env.sh" --non-interactive \
  --output "$base" >/dev/null 2>&1 || {
  echo "FAIL could not generate the base env file"
  exit 1
}

# ds_run <env-file-lines> <extra env...> -- <deploy.sh args...>
ds_run() {
  { cat "$base"; printf '%s\n' "$1"; } >"$work/env"
  chmod 600 "$work/env"
  shift
  envs=
  while [ "$1" != -- ]; do
    envs="$envs $1"
    shift
  done
  shift
  : >"$work/docker.log"
  # shellcheck disable=SC2086
  out=$(env -i PATH="$work/bin:$PATH" HOME="$work" DOCKER_LOG="$work/docker.log" \
    ENV_FILE="$work/env" DIGEST_FILE="$work/digests" $envs sh "$ds" "$@" 2>&1)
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
has() { grep -q -- "$1" "$2"; }
said() { printf '%s' "$out" | grep -q -- "$1"; }

prod="BACKUP_ENABLED=false
IMAGE_REGISTRY=$reg"
extra=COMPOSE_EXTRA=compose.prod.yaml

for bad in latest main feature/x 0123456 v1.4 1.4.0 "$sha-dirty"; do
  rm -f "$work/digests"
  ds_run "$prod
IMAGE_TAG=$bad" $extra -- pull
  check "refuse IMAGE_TAG=$bad" [ "$code" = 1 ]
  check "refuse IMAGE_TAG=$bad message" said "latest and branch names are refused"
  check "refuse IMAGE_TAG=$bad no compose" [ ! -s "$work/docker.log" ]
done

ds_run "$prod
IMAGE_TAG=" $extra -- pull
check "refuse empty IMAGE_TAG" [ "$code" = 1 ]

# Version: pull resolves and records all four digests, compose runs with them.
rm -f "$work/digests" "$work/digests.log"
ds_run "$prod
IMAGE_TAG=v1.4.0
IMAGE_DIGEST_API=sha256:stale" $extra -- pull --ignore-buildable
check "pull version exit 0" [ "$code" = 0 ]
for i in api worker migrate web; do
  I=$(printf '%s' "$i" | tr '[:lower:]' '[:upper:]')
  check "record $i" has "^IMAGE_DIGEST_$I=$(digest "$reg/cre-$i:v1.4.0")\$" "$work/digests"
done
check "record tag" has "^IMAGE_PIN_TAG=v1.4.0\$" "$work/digests"
check "compose pull uses pinned digest" has "compose .*pull --ignore-buildable api=$(digest "$reg/cre-api:v1.4.0") " "$work/docker.log"
check "compose gets prod file" has "compose.prod.yaml" "$work/docker.log"

# The tag moves after pull: up still runs the pulled digests and logs them.
ds_run "$prod
IMAGE_TAG=v1.4.0" $extra STUB_SALT=moved -- up -d
check "up exit 0" [ "$code" = 0 ]
check "up uses pulled digest" has "compose .*up -d api=$(digest "$reg/cre-api:v1.4.0") web=$(digest "$reg/cre-web:v1.4.0")\$" "$work/docker.log"
check "up records deploy" has "tag=v1.4.0 commit=.* api=$(digest "$reg/cre-api:v1.4.0") worker=.* migrate=.* web=$(digest "$reg/cre-web:v1.4.0")\$" "$work/digests.log"

# Other commands read the pin and do not append to the history.
ds_run "$prod
IMAGE_TAG=v1.4.0" $extra -- ps -a
check "ps exit 0" [ "$code" = 0 ]
check "ps no history line" [ "$(wc -l <"$work/digests.log")" -eq 1 ]

# IMAGE_TAG changed without a new pull: refuse.
ds_run "$prod
IMAGE_TAG=v1.5.0" $extra -- up -d
check "up after tag change refused" [ "$code" = 1 ]
check "up after tag change message" said "run deploy.sh pull first"
check "up after tag change no compose" [ ! -s "$work/docker.log" ]

# No pin file at all: refuse.
rm -f "$work/digests"
ds_run "$prod
IMAGE_TAG=v1.4.0" $extra -- up -d
check "up without pin refused" [ "$code" = 1 ]

# Full SHA works; pre-release versions work.
for tag in "$sha" v2.0.0-rc.1; do
  ds_run "$prod
IMAGE_TAG=$tag" $extra -- pull
  check "pull $tag exit 0" [ "$code" = 0 ]
  check "pull $tag record" has "^IMAGE_DIGEST_WEB=$(digest "$reg/cre-web:$tag")\$" "$work/digests"
done

# Without buildx: pull the image and read its repo digest.
rm -f "$work/digests"
ds_run "$prod
IMAGE_TAG=v1.4.0" $extra STUB_NO_BUILDX=1 -- pull
check "fallback exit 0" [ "$code" = 0 ]
check "fallback record" has "^IMAGE_DIGEST_MIGRATE=$(digest "$reg/cre-migrate:v1.4.0")\$" "$work/digests"

# A missing image fails the pull and keeps the previous pin.
cp "$work/digests" "$work/digests.before"
ds_run "$prod
IMAGE_TAG=v1.4.1" $extra STUB_NO_BUILDX=1 STUB_MISSING=cre-worker -- pull
check "missing image exit 1" [ "$code" = 1 ]
check "missing image message" said "cannot resolve the digest of $reg/cre-worker:v1.4.1"
check "missing image keeps pin" cmp -s "$work/digests" "$work/digests.before"

# A leftover CHANGEME, a loose file mode or a bad secret stops pull and up
# before any compose call or digest lookup.
for cmd in pull up; do
  rm -f "$work/digests"
  ds_run "$prod
IMAGE_TAG=v1.4.0
SMTP_PASSWORD=CHANGEME-smtp" $extra -- $cmd
  check "$cmd with CHANGEME exit 1" [ "$code" = 1 ]
  check "$cmd with CHANGEME names the key" said "SMTP_PASSWORD is still CHANGEME"
  check "$cmd with CHANGEME says deploy stopped" said "failed the check"
  check "$cmd with CHANGEME no compose" [ ! -s "$work/docker.log" ]
  check "$cmd with CHANGEME no pin file" [ ! -f "$work/digests" ]
done
ds_run "$prod
IMAGE_TAG=v1.4.0" $extra -- pull
chmod 644 "$work/env"
rm -f "$work/digests"
out=$(env -i PATH="$work/bin:$PATH" HOME="$work" DOCKER_LOG="$work/docker.log" \
  ENV_FILE="$work/env" DIGEST_FILE="$work/digests" $extra sh "$ds" pull 2>&1)
code=$?
check "loose env file mode exit 1" [ "$code" = 1 ]
check "loose env file mode message" said "want 600 or 400"
ds_run "$prod
SESSION_SECRET=short" $extra -- pull
check "short secret exit 1" [ "$code" = 1 ]
# Commands other than pull and up do not run the check.
ds_run "$prod
IMAGE_TAG=v1.4.0
SMTP_PASSWORD=CHANGEME-smtp" $extra -- ps
check "ps skips the env check" [ -z "$(printf '%s' "$out" | grep 'failed the check')" ]

# Without compose.prod.yaml (dev, staging on local builds) nothing is pinned.
rm -f "$work/digests"
ds_run "BACKUP_ENABLED=false
IMAGE_TAG=latest" -- up -d
check "dev exit 0" [ "$code" = 0 ]
# keys runs on its own before up, so its subpaths exist when Docker creates
# the other containers.
keys_line=$(grep -n 'run --rm keys' "$work/docker.log" | tail -1 | cut -d: -f1)
up_line=$(grep -n ' up -d' "$work/docker.log" | tail -1 | cut -d: -f1)
check "up runs keys first" [ -n "$keys_line" ] && [ -n "$up_line" ] && [ "$keys_line" -lt "$up_line" ]

# A rotated secret changes the hash label of the services that use it, and
# only theirs, so `up -d` recreates them (compose ignores secret contents).
rev_of() { sed -n "s/.*$1=\([0-9a-f]*\).*/\1/p" "$work/docker.log.rev"; }
ds_run "BACKUP_ENABLED=false" -- ps
api1=$(rev_of api) worker1=$(rev_of worker) db1=$(rev_of db)
ds_run "BACKUP_ENABLED=false
SESSION_SECRET=rotated-session-secret-0123456789abcdef0123456789" -- ps
check "hashes are set" [ -n "$api1" ] && [ -n "$db1" ]
check "a new SESSION_SECRET changes the api hash" [ "$(rev_of api)" != "$api1" ]
check "a new SESSION_SECRET keeps the worker hash" [ "$(rev_of worker)" = "$worker1" ]
check "a new SESSION_SECRET keeps the db hash" [ "$(rev_of db)" = "$db1" ]
check "the hash is not the secret" [ -z "$(grep rotated-session "$work/docker.log.rev")" ]
check "dev no pin file" [ ! -f "$work/digests" ]

# IPv6 on public-net is opt-in: compose.ipv6.yaml joins the file list only
# when PUBLIC_NET_IPV6 is true, and `up` warns while the daemon still has the
# userland proxy (IO-287).
ds_run "BACKUP_ENABLED=false" -- up -d
check "no ipv6 file by default" [ -z "$(grep compose.ipv6.yaml "$work/docker.log")" ]
ds_run "BACKUP_ENABLED=false
PUBLIC_NET_IPV6=false" -- up -d
check "no ipv6 file when off" [ -z "$(grep compose.ipv6.yaml "$work/docker.log")" ]
ds_run "BACKUP_ENABLED=false
PUBLIC_NET_IPV6=true" -- up -d
check "ipv6 file when on" has "compose.ipv6.yaml" "$work/docker.log"
check "no warning without the userland proxy" [ -z "$(printf '%s' "$out" | grep 'userland proxy')" ]
ds_run "BACKUP_ENABLED=false
PUBLIC_NET_IPV6=True" STUB_USERLAND_PROXY=true -- up -d
check "ipv6 flag is case-insensitive" has "compose.ipv6.yaml" "$work/docker.log"
check "warns while the userland proxy is on" said "userland proxy"
ds_run "BACKUP_ENABLED=false
PUBLIC_NET_IPV6=true" STUB_USERLAND_PROXY=true -- ps
check "ps does not warn" [ -z "$(printf '%s' "$out" | grep 'userland proxy')" ]

# The Cloudflare proxy mode is opt-in (IO-245): compose.cloudflare.yaml joins
# the file list only for EDGE_PROXY=cloudflare, in any case; none is the
# default; any other value is refused before compose runs.
ds_run "BACKUP_ENABLED=false" -- up -d
check "no cloudflare file by default" [ -z "$(grep compose.cloudflare.yaml "$work/docker.log")" ]
ds_run "BACKUP_ENABLED=false
EDGE_PROXY=none" -- up -d
check "no cloudflare file for none" [ "$code" = 0 ] && ! grep -q compose.cloudflare.yaml "$work/docker.log"
ds_run "BACKUP_ENABLED=false
EDGE_PROXY=" -- up -d
check "no cloudflare file for an empty value" [ "$code" = 0 ] && ! grep -q compose.cloudflare.yaml "$work/docker.log"
ds_run "BACKUP_ENABLED=false
EDGE_PROXY=NONE" -- up -d
check "none is case-insensitive" [ "$code" = 0 ] && ! grep -q compose.cloudflare.yaml "$work/docker.log"
ds_run "BACKUP_ENABLED=false
EDGE_PROXY=cloudflare" -- up -d
check "cloudflare file for cloudflare" has "compose.cloudflare.yaml" "$work/docker.log"
ds_run "BACKUP_ENABLED=false
EDGE_PROXY=Cloudflare" -- up -d
check "cloudflare is case-insensitive" has "compose.cloudflare.yaml" "$work/docker.log"
for bad in cloudflared proxy true cf "cloudflare,none"; do
  ds_run "BACKUP_ENABLED=false
EDGE_PROXY=$bad" -- up -d
  check "refuse EDGE_PROXY=$bad" [ "$code" = 1 ]
  check "refuse EDGE_PROXY=$bad message" said "is not none or cloudflare"
  check "refuse EDGE_PROXY=$bad no compose" [ ! -s "$work/docker.log" ]
done

# With backup on, db runs the locally built cre-pgbackrest:local, which no
# registry has: deploy.sh tells compose never to pull it.
ds_run "BACKUP_ENABLED=false" -- ps
check "backup off: compose pulls db as usual" [ -z "$(sed -n 's/.*dbpull=\([a-z]*\).*/\1/p' "$work/docker.log.rev")" ]
ds_run "BACKUP_ENABLED=true" -- ps
check "backup on: db is never pulled" has "dbpull=never" "$work/docker.log.rev"

[ "$fails" -eq 0 ] || {
  echo "$fails failure(s)"
  exit 1
}
echo "all passed"
