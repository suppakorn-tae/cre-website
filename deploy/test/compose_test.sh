#!/bin/sh
# Network segregation in the compose files (ISO/IEC 27001:2022 Annex A 8.20,
# 8.22). POSIX sh, needs `docker compose` and jq:
#   sh deploy/test/compose_test.sh
# It renders the stacks with `docker compose config` (no container starts) and
# checks the rules in the architecture decisions, "Networking & routing":
# only Caddy publishes ports (80 and 443) and sits on public-net, private-net
# is internal, only api and backup reach egress-net, and no service runs
# privileged or on the host network. Without docker it skips, except in CI.
#
# Secrets and service accounts (ASVS V13.2.1, V13.2.2, V13.3.1, V13.3.2): no
# secret is in a container's environment, each service gets only its own
# compose secrets (files, mode 0400) and only its own folder of the `keys`
# volume, the RustFS root key reaches only rustfs and s3-init, the api and
# worker sign in to Valkey as their own users, and Valkey and Gotenberg start
# through the wrappers that turn on their authentication.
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
  # keys makes files in a volume and needs no network at all.
  eq "keys has no network" '.services.keys.network_mode // ""' none
  eq "every other service is on private-net" \
    '[.services | to_entries[] | select(.key != "keys") | select((.value.networks // {} | has("private-net")) | not) | .key] | join(",")' ""
  eq "no host network" \
    '[.services | to_entries[] | select(.value.network_mode != null and .value.network_mode != "none") | .key] | join(",")' ""
  eq "no privileged service" \
    '[.services | to_entries[] | select(.value.privileged == true) | .key] | join(",")' ""
}

# Names that hold a secret. None may be in a container's environment; the
# services get NAME_FILE instead.
secret_vars='["SESSION_SECRET","DATABASE_URL","MIGRATE_DATABASE_URL","POSTGRES_PASSWORD",
"APP_DB_PASSWORD","SMTP_PASSWORD","GOOGLE_CLIENT_SECRET","S3_ACCESS_KEY","S3_SECRET_KEY",
"VALKEY_PASSWORD","GOTENBERG_PASSWORD","GOTENBERG_API_BASIC_AUTH_PASSWORD",
"RUSTFS_ACCESS_KEY","RUSTFS_SECRET_KEY","BACKUP_S3_KEY","BACKUP_S3_SECRET",
"BACKUP_LOCK_S3_KEY","BACKUP_LOCK_S3_SECRET","BACKUP_CIPHER_PASS"]'

# secrets_of <service>: its compose secrets, sorted, comma-joined.
secrets_of() {
  printf '[.services["%s"].secrets // [] | .[].source] | sort | join(",")' "$1"
}

# The jq filters use $s as a jq variable, not a shell one.
# shellcheck disable=SC2016
check_secrets() {
  stack=$1 backup=$2
  eq "no secret variable in any environment" \
    "[.services | to_entries[] | .key as \$s | (.value.environment // {} | keys[]) as \$k
      | select($secret_vars | index(\$k)) | \"\(\$s).\(\$k)\"] | join(\",\")" ""
  eq "api secrets" "$(secrets_of api)" database_url,google_client_secret,session_secret,smtp_password
  eq "worker secrets" "$(secrets_of worker)" database_url
  eq "migrate secrets" "$(secrets_of migrate)" app_db_password,migrate_database_url
  eq "db secrets" "$(secrets_of db)" postgres_password
  eq "rustfs secrets" "$(secrets_of rustfs)" s3_root_access_key,s3_root_secret_key
  eq "s3-init secrets" "$(secrets_of s3-init)" s3_root_access_key,s3_root_secret_key
  if [ "$backup" = 1 ]; then
    eq "backup secrets" "$(secrets_of backup)" \
      backup_cipher_pass,backup_lock_s3_key,backup_lock_s3_secret,backup_s3_key,backup_s3_secret
  fi
  eq "only rustfs and s3-init get the root key" \
    '[.services | to_entries[] | select([.value.secrets // [] | .[].source] | index("s3_root_secret_key")) | .key] | sort | join(",")' \
    rustfs,s3-init
  eq "every secret file is mode 0400" \
    '[.services | to_entries[] | .key as $s | .value.secrets // [] | .[] | select(.mode != "0400") | "\($s).\(.source)"] | join(",")' ""
  # The keys volume: the keys service mounts all of it, every other user only
  # its own folder, read only.
  eq "keys volume folders" \
    '[.services | to_entries[] | .key as $s | .value.volumes // [] | .[] | select(.source == "keys")
      | "\($s)=\(.volume.subpath // "ALL")\(if .read_only then "" else ":rw" end)"] | sort | join(",")' \
    "$(if [ "$backup" = 1 ]; then printf 'api=api,backup=backup,'; else printf 'api=api,'; fi)caddy=caddy,db=db,gotenberg=gotenberg,keys=ALL:rw,migrate=migrate,rustfs=rustfs,s3-init=s3-init,valkey=valkey,web=web,worker=worker"
  eq "api valkey user" '.services.api.environment.VALKEY_USERNAME' api
  eq "worker valkey user" '.services.worker.environment.VALKEY_USERNAME' worker
  eq "valkey starts with its acl" '.services.valkey.entrypoint | join(" ")' "tini -- /bin/sh /opt/cre/valkey-start.sh"
  eq "gotenberg starts with basic auth" '.services.gotenberg.entrypoint | join(" ")' \
    "/usr/bin/tini -- /bin/sh /opt/cre/gotenberg-start.sh"
  # PDF render limits: Gotenberg answers first (90s), then the worker's own
  # attempt limit (120s), and two attempts fit in the job limit (5m).
  eq "gotenberg render limit" '.services.gotenberg.environment.GOTENBERG_API_TIMEOUT' 90s
  eq "gotenberg chromium start limit" '.services.gotenberg.environment.GOTENBERG_CHROMIUM_START_TIMEOUT' 90s
  eq "gotenberg api start limit" '.services.gotenberg.environment.GOTENBERG_API_START_TIMEOUT' 120s
  # Its /health is slow on a small host: a 3s health check killed curl
  # mid-handshake ("TLS handshake error ... connection reset by peer").
  eq "gotenberg health check timeout" '.services.gotenberg.healthcheck.timeout' 25s
  eq "worker pdf attempt limit" '.services.worker.environment.PDF_TIMEOUT' 120s
  # The Go binaries read only the NAME_FILE variables listed in secretenv.Names;
  # any other one would leave NAME empty at run time.
  names=$(sed -n '/^var Names = \[\]string{/,/^}/p' "$here/../../backend/internal/platform/secretenv/secretenv.go" |
    grep -o '"[A-Z0-9_]*"' | tr -d '"' | sort | tr '\n' ' ')
  for svc in api worker migrate; do
    missing=
    for v in $(jq -r ".services[\"$svc\"].environment // {} | keys[] | select(endswith(\"_FILE\")) | select(startswith(\"TLS_\") | not)" "$work/$stack.json"); do
      case " $names" in *" ${v%_FILE} "*) ;; *) missing="$missing ${v%_FILE}" ;; esac
    done
    if [ -z "$missing" ]; then ok "$stack: $svc reads every secret file it gets"; else
      fail "$stack: $svc gets NAME_FILE for names not in secretenv.Names:$missing"
    fi
  done
  # Internal TLS (ASVS V12.3.1, V12.3.3, V12.3.4): every server on private-net
  # speaks TLS only, and every client checks the internal CA.
  eq "db turns on tls" '.services.db.command | map(select(. == "ssl=on" or . == "hba_file=/etc/postgresql/pg_hba.conf")) | length' 2
  eq "postgres clients verify the server" \
    '[.services.api.environment.PGSSLMODE, .services.worker.environment.PGSSLMODE, .services.migrate.environment.PGSSLMODE] | join(",")' \
    verify-full,verify-full,verify-full
  eq "valkey has no plain port" '.services.valkey.command | join(" ") | test("--port 0 --tls-port 6379")' true
  eq "the app uses valkey over tls" '[.services.api.environment.VALKEY_TLS, .services.worker.environment.VALKEY_TLS] | join(",")' true,true
  eq "rustfs serves tls" '.services.rustfs.environment.RUSTFS_TLS_PATH' /run/cre/tls
  eq "api serves tls" '.services.api.environment.TLS_CERT_FILE' /run/cre/tls/tls.crt
  eq "web serves tls" '.services.web.environment.WEB_TLS_CERT_FILE' /run/cre/tls/tls.crt
  eq "go clients trust the internal ca" \
    '[.services.api.environment.SSL_CERT_DIR, .services.worker.environment.SSL_CERT_DIR] | join(",")' /run/cre/ca,/run/cre/ca
  eq "web trusts the internal ca" '.services.web.environment.NODE_EXTRA_CA_CERTS' /run/cre/ca/ca.crt
  eq "worker http on loopback only" '.services.worker.environment.HTTP_ADDR' 127.0.0.1:4001
  eq "no plain http to an internal service" \
    '[.services | to_entries[] | .key as $s | (.value.environment // {}) | to_entries[]
      | select((.value | tostring) | test("^http://(api|web|rustfs|gotenberg|db|valkey)[:/]")) | "\($s).\(.key)"] | join(",")' ""
  eq "the app waits for s3-init" \
    '[.services.api.depends_on["s3-init"].condition, .services.worker.depends_on["s3-init"].condition] | join(",")' \
    service_completed_successfully,service_completed_successfully
}

# The client address (IO-287): private-net has a fixed subnet and Caddy a fixed
# address on it, inside the subnet and outside the pool the other containers
# draw from. The api trusts X-Forwarded-For from that one address (a /32, not
# the subnet, so web cannot forge a client address) and no other service needs
# it: the worker serves no client. Web reaches the api only with GET reads that
# write no session or audit row.
check_client_ip() {
  stack=$1
  eq "private-net has one fixed subnet" '.networks["private-net"].ipam.config | length' 1
  eq "caddy has a fixed address on private-net" \
    '.services.caddy.networks["private-net"].ipv4_address' 172.30.0.2
  eq "caddy's address is in the subnet and outside the pool" \
    '.networks["private-net"].ipam.config[0] | "\(.subnet) \(.ip_range)"' "172.30.0.0/24 172.30.0.128/25"
  eq "api trusts only caddy's address" '.services.api.environment.TRUSTED_PROXIES' 172.30.0.2/32
  eq "only caddy has a fixed address" \
    '[.services | to_entries[] | select(.value.networks // {} | to_entries | any(.value.ipv4_address != null)) | .key] | join(",")' caddy
  eq "web is not a trusted proxy" \
    '[.services | to_entries[] | select(.value.environment.TRUSTED_PROXIES != null) | .key] | join(",")' api
}

# Production logs go to the host journal with the tag the forwarder selects
# (ASVS V16.4.2, V16.4.3; deploy/logs/setup.sh).
check_logs() {
  stack=$1
  eq "every service logs to the journal" \
    '[.services | to_entries[] | select(.value.logging.driver != "journald") | .key] | join(",")' ""
  eq "every log tag starts with cre." \
    '[.services | to_entries[] | select((.value.logging.options.tag // "") | startswith("cre.") | not) | .key] | join(",")' ""
}

render prod backup "$prod_env" compose.yaml compose.backup.yaml compose.prod.yaml
[ -s "$work/prod.json" ] && check_stack prod api,backup && check_secrets prod 1 && check_logs prod && check_client_ip prod

# deploy.sh sets these with backup on: the local db image is never pulled.
(
  export DB_IMAGE=cre-pgbackrest:local DB_PULL_POLICY=never
  render prod-wrapper backup "$prod_env" compose.yaml compose.backup.yaml compose.prod.yaml
)
stack=prod-wrapper
[ -s "$work/prod-wrapper.json" ] && eq "the local db image is never pulled" '.services.db.pull_policy' never
stack=prod
[ -s "$work/prod.json" ] && eq "db is pulled when missing by default" '.services.db.pull_policy' missing

render prod-nobackup "" "$prod_env" compose.yaml compose.backup.yaml compose.prod.yaml
[ -s "$work/prod-nobackup.json" ] && check_stack prod-nobackup api && check_secrets prod-nobackup 0 && check_logs prod-nobackup && check_client_ip prod-nobackup

# A host with backup off need not set any BACKUP_* value: the backup secrets
# are read from the environment only when the backup profile is on, but the
# files are always merged, so they must still render.
grep -v '^BACKUP_' "$prod_env" >"$work/nobackup.env"
echo 'BACKUP_ENABLED=false' >>"$work/nobackup.env"
render nobackup-unset "" "$work/nobackup.env" compose.yaml compose.backup.yaml
render nobackup-unset-prod "" "$work/nobackup.env" compose.yaml compose.backup.yaml compose.prod.yaml
for n in nobackup-unset nobackup-unset-prod; do
  if [ -s "$work/$n.json" ]; then
    stack=$n
    eq "backup is not started" '[.services | to_entries[] | select(.key == "backup")] | length' 0
  fi
done

render dev dev "$compose/.env.example" compose.yaml
[ -s "$work/dev.json" ] && check_stack dev api && check_secrets dev 0 && check_client_ip dev

render e2e test "$here/../../e2e/compose.env" compose.yaml compose.test.yaml
[ -s "$work/e2e.json" ] && check_secrets e2e 0 && check_client_ip e2e

# The load test overlay (loadtest/run.sh) must not change any of it.
render loadtest "" "$here/../../loadtest/compose.env" compose.yaml "../../loadtest/compose.loadtest.yaml"
[ -s "$work/loadtest.json" ] && check_client_ip loadtest

# The address can be moved with the env file, and the api follows Caddy.
printf 'PRIVATE_NET_SUBNET=10.99.0.0/24\nPRIVATE_NET_RANGE=10.99.0.128/25\nCADDY_PRIVATE_IP=10.99.0.5\n' >"$work/moved.env"
cat "$compose/.env.example" "$work/moved.env" >"$work/moved-full.env"
render moved dev "$work/moved-full.env" compose.yaml
if [ -s "$work/moved.json" ]; then
  stack=moved
  eq "api trusts caddy's moved address" '.services.api.environment.TRUSTED_PROXIES' 10.99.0.5/32
  eq "caddy's moved address" '.services.caddy.networks["private-net"].ipv4_address' 10.99.0.5
fi

# IPv6 on public-net is opt-in (compose.ipv6.yaml, IO-287). Without the overlay
# public-net is exactly as before, so a host without IPv6 never meets it. With
# it, only public-net (the network Caddy publishes on) gets IPv6, on a ULA
# subnet that cannot overlap private-net's IPv4 one, and the subnet can move.
check_public_v6() {
  stack=$1
  eq "public-net has IPv6 off by default" '.networks["public-net"].enable_ipv6 // false' false
  eq "public-net has no fixed subnet by default" '.networks["public-net"].ipam.config // [] | length' 0
}
for n in prod dev; do
  [ -s "$work/$n.json" ] && check_public_v6 "$n"
done
render prod-ipv6 backup "$prod_env" compose.yaml compose.backup.yaml compose.prod.yaml compose.ipv6.yaml
if [ -s "$work/prod-ipv6.json" ]; then
  stack=prod-ipv6
  check_stack prod-ipv6 api,backup
  check_client_ip prod-ipv6
  eq "public-net has IPv6 on" '.networks["public-net"].enable_ipv6' true
  eq "public-net has one ULA subnet" '.networks["public-net"].ipam.config | map(.subnet) | join(",")' "fd00:c4e:1::/64"
  eq "only public-net has IPv6" \
    '[.networks | to_entries[] | select(.value.enable_ipv6 == true) | .key] | join(",")' public-net
  eq "private-net is still internal and IPv4 only" \
    '.networks["private-net"] | "\(.internal) \(.enable_ipv6 // false)"' "true false"
  eq "private-net has no IPv6 subnet, so the two cannot overlap" \
    '[.networks["private-net"].ipam.config[].subnet | select(contains(":"))] | length' 0
fi
printf 'PUBLIC_NET_SUBNET6=fd00:abcd:2::/64\n' >"$work/v6moved.env"
cat "$prod_env" "$work/v6moved.env" >"$work/v6moved-full.env"
render v6moved backup "$work/v6moved-full.env" compose.yaml compose.backup.yaml compose.prod.yaml compose.ipv6.yaml
if [ -s "$work/v6moved.json" ]; then
  stack=v6moved
  eq "the IPv6 subnet follows PUBLIC_NET_SUBNET6" '.networks["public-net"].ipam.config[0].subnet' "fd00:abcd:2::/64"
fi

# The Cloudflare proxy mode is opt-in (compose.cloudflare.yaml, IO-245). It
# changes Caddy's mounts and nothing else: without it Caddy has only the
# production Caddyfile and no list of trusted proxies; with it Caddy has the
# cloudflare Caddyfile, the ranges, the origin-pull CA and the folder with the
# Origin CA certificate and key (read-only, never created by compose), and
# every other service, network and setting renders the same.
caddy_mounts() { # the target=source-name of each Caddy mount, sorted
  printf '[.services.caddy.volumes[] | "\\(.target)=\\(.source | split("/") | last)"] | sort | join(",")'
}
caddy_src() { # the host path mounted at <target>
  printf '.services.caddy.volumes[] | select(.target == "%s") | .source' "$1"
}
for n in prod prod-nobackup; do
  [ -s "$work/$n.json" ] || continue
  stack=$n
  eq "caddy has no cloudflare mount" "$(caddy_mounts)" \
    "/data=caddy-data,/etc/caddy/Caddyfile=Caddyfile.prod,/run/cre=keys"
  if grep -q '^[[:space:]]*trusted_proxies' "$(jq -r "$(caddy_src /etc/caddy/Caddyfile)" "$work/$n.json")"; then
    fail "$n: the production Caddyfile has a trusted_proxies list"
  else
    ok "$n: no trusted_proxies list without the cloudflare mode"
  fi
done
render prod-cloudflare backup "$prod_env" compose.yaml compose.backup.yaml compose.prod.yaml compose.cloudflare.yaml
if [ -s "$work/prod-cloudflare.json" ]; then
  stack=prod-cloudflare
  check_stack prod-cloudflare api,backup && check_secrets prod-cloudflare 1 && check_logs prod-cloudflare &&
    check_client_ip prod-cloudflare
  eq "caddy mounts the cloudflare files" "$(caddy_mounts)" \
    "/data=caddy-data,/etc/caddy/Caddyfile=Caddyfile.cloudflare,/etc/caddy/cloudflare-ips.caddy=cloudflare-ips.caddy,/etc/caddy/cloudflare-origin-pull-ca.pem=cloudflare-origin-pull-ca.pem,/run/cloudflare=.cloudflare,/run/cre=keys"
  eq "the Origin CA folder is read-only and never created by compose" \
    '.services.caddy.volumes[] | select(.target == "/run/cloudflare") | "\(.read_only) \(.bind.create_host_path)"' "true false"
  eq "every cloudflare mount except the folder is read-only" \
    '[.services.caddy.volumes[] | select(.type == "bind" and (.read_only | not)) | .target] | join(",")' ""
  eq "caddy's environment is unchanged and holds no certificate or key" \
    '.services.caddy.environment | keys | join(",")' ACME_EMAIL,SITE_ADDRESS
  eq "no service has a Cloudflare setting in its environment" \
    '[.services | to_entries[] | .value.environment // {} | keys[] | select(test("CLOUDFLARE|EDGE_PROXY"))] | length' 0
  eq "api still trusts only caddy's address" '.services.api.environment.TRUSTED_PROXIES' 172.30.0.2/32
  eq "only caddy publishes ports" \
    '[.services | to_entries[] | select(.value.ports != null) | .key] | join(",")' caddy
  eq "caddy still publishes 80 and 443 only" \
    '[.services.caddy.ports[] | .target] | sort | join(",")' 80,443
  if grep -q '^trusted_proxies static' "$(jq -r "$(caddy_src /etc/caddy/cloudflare-ips.caddy)" "$work/prod-cloudflare.json")"; then
    ok "the cloudflare ranges are mounted"
  else
    fail "the mounted ranges file has no trusted_proxies list"
  fi
  # Nothing but Caddy's mounts differs from the same stack without the mode.
  if [ -s "$work/prod.json" ]; then
    jq -S 'del(.services.caddy.volumes)' "$work/prod.json" >"$work/prod.rest"
    jq -S 'del(.services.caddy.volumes)' "$work/prod-cloudflare.json" >"$work/cf.rest"
    if cmp -s "$work/prod.rest" "$work/cf.rest"; then
      ok "prod-cloudflare: everything except Caddy's mounts renders as without it"
    else
      fail "prod-cloudflare differs from prod beyond Caddy's mounts: $(diff "$work/prod.rest" "$work/cf.rest" | head -n 6)"
    fi
  fi
fi
printf 'CLOUDFLARE_ORIGIN_DIR=/srv/cre-origin\n' >"$work/cfdir.env"
cat "$prod_env" "$work/cfdir.env" >"$work/cfdir-full.env"
render cfdir backup "$work/cfdir-full.env" compose.yaml compose.backup.yaml compose.prod.yaml compose.cloudflare.yaml
if [ -s "$work/cfdir.json" ]; then
  stack=cfdir
  eq "CLOUDFLARE_ORIGIN_DIR moves the folder" "$(caddy_src /run/cloudflare)" /srv/cre-origin
fi

# Production stops at `up` when a required secret is empty, without the
# value ever reaching a container (x-required in compose.prod.yaml).
# x-required is in compose.yaml (APP_DB_PASSWORD) and compose.prod.yaml (the
# rest), so check one name from each survives the merge.
for var in SESSION_SECRET APP_DB_PASSWORD; do
  grep -v "^$var=" "$prod_env" >"$work/nosecret.env"
  echo "$var=" >>"$work/nosecret.env"
  if (cd "$compose" && docker compose -p cre --env-file "$work/nosecret.env" -f compose.yaml \
    -f compose.backup.yaml -f compose.prod.yaml config -q) >/dev/null 2>"$work/nosecret.err"; then
    fail "prod renders with an empty $var"
  elif grep -q "$var" "$work/nosecret.err"; then
    ok "prod refuses an empty $var"
  else
    fail "prod refuses an empty $var for another reason: $(head -n 2 "$work/nosecret.err")"
  fi
done

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
