#!/usr/bin/env bash
# Write .env.prod from deploy/compose/env.prod.example for the first deploy.
#
#   deploy/init-env.sh [--domain D] [--acme-email E] [--registry R]
#                      [--image-tag T] [--edge-proxy none|cloudflare]
#                      [--non-interactive] [--force] [--output FILE] [--example FILE]
#   deploy/init-env.sh --check [FILE]        (default .env.prod)
#
# Generates the random secrets, keeps the database passwords in step with
# DATABASE_URL and MIGRATE_DATABASE_URL, and asks for the rest (or reads
# INIT_<KEY> from the environment, for example INIT_SMTP_PASSWORD). Values it
# cannot get stay CHANGEME with --non-interactive or when no terminal is
# attached. Secrets are never printed, never passed as arguments, and the
# file is written with mode 600. --edge-proxy cloudflare (or INIT_EDGE_PROXY)
# writes EDGE_PROXY=cloudflare, for a site behind the Cloudflare proxy; the
# default is none. --check lists problems by key name only and exits 1 if it
# finds any; with EDGE_PROXY=cloudflare it also checks the Origin CA files.
set -eu
set +x
umask 077

here=$(cd "$(dirname "$0")" && pwd)
example="$here/compose/env.prod.example"
output=.env.prod
mode=init
force=0
interactive=1
domain=${INIT_DOMAIN:-}
check_file=
edge=${INIT_EDGE_PROXY:-}

die() {
  echo "init-env: $*" >&2
  exit 2
}

need() { [ "$1" -gt 1 ] || die "$2 needs a value"; }

# The same rule as pin_images in deploy/backup/deploy.sh (keep them identical):
# a release version (v1.4.0, pre-release allowed) or a full 40-character git SHA.
tag_re='^(v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?|[0-9a-f]{40})$'
valid_tag() { [[ $1 =~ $tag_re ]]; }
tag_hint="a release version such as v1.4.0 or a full 40-character git SHA; latest and branch names are refused"

while [ $# -gt 0 ]; do
  case $1 in
    --check)
      mode=check
      if [ $# -gt 1 ] && [ "${2#-}" = "$2" ]; then
        check_file=$2
        shift
      fi
      ;;
    --force) force=1 ;;
    --non-interactive) interactive=0 ;;
    --domain) need $# "$1"; domain=$2; shift ;;
    --acme-email) need $# "$1"; export INIT_ACME_EMAIL=$2; shift ;;
    --registry) need $# "$1"; export INIT_IMAGE_REGISTRY=$2; shift ;;
    --image-tag)
      need $# "$1"
      valid_tag "$2" || die "IMAGE_TAG must be $tag_hint"
      export INIT_IMAGE_TAG=$2
      shift
      ;;
    --edge-proxy)
      need $# "$1"
      case $2 in none | cloudflare) edge=$2 ;; *) die "--edge-proxy is none or cloudflare" ;; esac
      shift
      ;;
    --output) need $# "$1"; output=$2; shift ;;
    --example) need $# "$1"; example=$2; shift ;;
    -h | --help)
      sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done

case $edge in
  '' | none | cloudflare) ;;
  *) die "INIT_EDGE_PROXY is none or cloudflare" ;;
esac

# deploy/backup/deploy.sh sources the env file in a shell, then compose reads
# the exported variables. A value is therefore safe only if the shell leaves it
# alone: no whitespace, quotes, $, backticks, ; & | < > ( ) \\, no CR or LF.
unsafe_value() { # unsafe_value <value>: succeeds when the value is not plain
  case $1 in
    *[!A-Za-z0-9._~:/@%+,=?-]*) return 0 ;;
    *) return 1 ;;
  esac
}

# ---------------------------------------------------------------- check mode

do_check() {
  local file=$1 line key val bad=0 n k perm pg app
  local -A v=()
  local -a placeholders=() unsafe=()
  [ -f "$file" ] || die "no such file: $file"

  fail() {
    echo "FAIL $*"
    bad=$((bad + 1))
  }

  # check_origin_files <CLOUDFLARE_ORIGIN_DIR value> <SITE_ADDRESS value>:
  # origin.pem and origin.key exist, the key is private, they belong together,
  # the certificate is valid and covers the site. Same default folder and same
  # relative-path rule as compose.cloudflare.yaml. Prints paths, never contents.
  check_origin_files() {
    local dir=$1 host=$2 pem key kperm a b
    [ -n "$dir" ] || dir=$here/../.cloudflare
    case $dir in /*) ;; *) dir=$here/compose/$dir ;; esac
    pem=$dir/origin.pem
    key=$dir/origin.key
    if [ ! -f "$pem" ]; then
      fail "EDGE_PROXY=cloudflare: $pem is missing (the Origin CA certificate from the Cloudflare dashboard)"
    fi
    if [ ! -f "$key" ]; then
      fail "EDGE_PROXY=cloudflare: $key is missing (the Origin CA private key from the Cloudflare dashboard)"
    elif kperm=$(stat -c %a "$key" 2>/dev/null) || kperm=$(stat -f %Lp "$key" 2>/dev/null); then
      case $kperm in
        600 | 400) ;;
        *) fail "$key mode is $kperm, want 600 or 400" ;;
      esac
    fi
    [ -f "$pem" ] && [ -f "$key" ] && command -v openssl >/dev/null 2>&1 || return 0
    if ! a=$(openssl x509 -in "$pem" -noout -pubkey 2>/dev/null | openssl sha256 2>/dev/null) || [ -z "$a" ] ||
      ! openssl x509 -in "$pem" -noout >/dev/null 2>&1; then
      fail "$pem is not a PEM certificate"
      return 0
    fi
    if ! b=$(openssl pkey -in "$key" -pubout 2>/dev/null | openssl sha256 2>/dev/null) ||
      ! openssl pkey -in "$key" -noout >/dev/null 2>&1; then
      fail "$key is not a PEM private key"
      return 0
    fi
    [ "$a" = "$b" ] || fail "$key is not the key of $pem"
    openssl x509 -in "$pem" -noout -checkend 0 >/dev/null 2>&1 || fail "$pem has expired"
    if [ -n "$host" ] && ! openssl x509 -in "$pem" -noout -checkhost "$host" 2>/dev/null | grep -q 'does match'; then
      fail "$pem does not cover $host (SITE_ADDRESS); make the Origin CA certificate for that host name"
    fi
  }

  while IFS= read -r line || [ -n "$line" ]; do
    case $line in '' | '#'*) continue ;; esac
    case $line in *=*) ;; *) continue ;; esac
    key=${line%%=*}
    val=${line#*=}
    v[$key]=$val
    case $val in *CHANGEME*) placeholders+=("$key") ;; esac
    if unsafe_value "$val"; then unsafe+=("$key"); fi
  done <"$file"

  for k in ${placeholders[@]+"${placeholders[@]}"}; do
    fail "$k is still CHANGEME"
  done

  for k in ${unsafe[@]+"${unsafe[@]}"}; do
    fail "$k has a character the shell would change (space, quote, \$, backtick, ; & | < > ( ) \\, CR); use plain characters"
  done

  pg=${v[POSTGRES_PASSWORD]:-}
  app=${v[APP_DB_PASSWORD]:-}
  for k in SESSION_SECRET POSTGRES_PASSWORD APP_DB_PASSWORD DATABASE_URL MIGRATE_DATABASE_URL \
    S3_ACCESS_KEY S3_SECRET_KEY BACKUP_CIPHER_PASS; do
    [ -n "${v[$k]:-}" ] || fail "$k is missing or empty"
  done
  if [ -n "$pg" ] && [ "$pg" = "$app" ]; then
    fail "POSTGRES_PASSWORD and APP_DB_PASSWORD are equal"
  fi
  for k in POSTGRES_PASSWORD APP_DB_PASSWORD; do
    case ${v[$k]:-} in
      '' | *CHANGEME*) ;;
      *[!A-Za-z0-9]*) fail "$k has characters that need URL escaping (use letters and digits only)" ;;
    esac
  done
  if [ -n "$app" ]; then
    case ${v[DATABASE_URL]:-} in
      *"://cre_app:$app@"*) ;;
      *) fail "DATABASE_URL does not use cre_app with APP_DB_PASSWORD" ;;
    esac
  fi
  if [ -n "$pg" ]; then
    case ${v[MIGRATE_DATABASE_URL]:-} in
      *"://${v[POSTGRES_USER]:-cre_owner}:$pg@"*) ;;
      *) fail "MIGRATE_DATABASE_URL does not use POSTGRES_USER with POSTGRES_PASSWORD" ;;
    esac
  fi
  # Compose sets TLS with certificate checks (PGSSLMODE=verify-full); a mode
  # in the URL would win over it, and the database refuses plain connections.
  # Only the query string counts: every sslmode parameter in it must be
  # verify-full (a second one after a good one still wins in libpq).
  for k in DATABASE_URL MIGRATE_DATABASE_URL; do
    url=${v[$k]:-}
    query=
    case $url in *\?*) query=${url#*\?} ;; esac
    IFS='&' read -ra params <<<"$query"
    for p in "${params[@]}"; do
      case $p in
        sslmode=verify-full) ;;
        sslmode=*)
          fail "$k sets sslmode; remove ?sslmode=... (the database needs TLS, compose turns it on)"
          break
          ;;
      esac
    done
  done
  case ${v[IMAGE_TAG]:-} in
    '') fail "IMAGE_TAG is missing or empty" ;;
    *CHANGEME*) ;;
    *) valid_tag "${v[IMAGE_TAG]}" || fail "IMAGE_TAG is not $tag_hint" ;;
  esac
  n=${#v[SESSION_SECRET]}
  if [ "$n" -gt 0 ] && [ "$n" -lt 32 ]; then fail "SESSION_SECRET is shorter than 32 characters"; fi
  # Optional: compose supplies 30m and 7d when the key is missing or empty,
  # so an .env.prod written before these keys existed still passes. A value
  # that is set must look like a duration (the api checks the range: at least
  # 5m, at most the lifetime); this catches a typo before the first start.
  for k in SESSION_IDLE_TIMEOUT REMEMBER_IDLE_TIMEOUT; do
    case ${v[$k]:-} in
      '' | *CHANGEME*) ;;
      *) [[ ${v[$k]} =~ ^([0-9]+[hms])+$|^[0-9]+d$ ]] || fail "$k is not a duration such as 30m, 12h or 7d" ;;
    esac
  done
  # The proxy mode (IO-245): deploy.sh refuses any other value than none or
  # cloudflare. Behind Cloudflare, Caddy needs the Origin CA certificate and
  # key as files on the host; a missing or mismatched pair would only show as
  # a Caddy that does not start, so look at them here.
  case $(printf '%s' "${v[EDGE_PROXY]:-none}" | tr '[:upper:]' '[:lower:]') in
    none) ;;
    cloudflare) check_origin_files "${v[CLOUDFLARE_ORIGIN_DIR]:-}" "${v[SITE_ADDRESS]:-}" ;;
    *) fail "EDGE_PROXY is not none or cloudflare" ;;
  esac
  n=${#v[BACKUP_CIPHER_PASS]}
  if [ "$n" -gt 0 ] && [ "$n" -lt 16 ]; then fail "BACKUP_CIPHER_PASS is shorter than 16 characters"; fi

  if perm=$(stat -c %a "$file" 2>/dev/null) || perm=$(stat -f %Lp "$file" 2>/dev/null); then
    case $perm in
      600 | 400) ;;
      *) fail "$file mode is $perm, want 600 or 400" ;;
    esac
  fi

  if [ "$bad" -gt 0 ]; then
    echo "init-env: $bad problem(s) in $file"
    return 1
  fi
  echo "init-env: $file ok"
}

if [ "$mode" = check ]; then
  if do_check "${check_file:-.env.prod}"; then exit 0; else exit 1; fi
fi

# ----------------------------------------------------------------- init mode

[ -f "$example" ] || die "template not found: $example"
if [ -e "$output" ] && [ "$force" -ne 1 ]; then
  die "$output exists; use --force to replace it (a timestamped backup is kept)"
fi
[ -t 0 ] || interactive=0

hex() { # hex <bytes>
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$1"
  else
    od -An -vtx1 -N "$1" /dev/urandom | tr -d ' \n'
  fi
}

session=$(hex 32)
pg=$(hex 24)
app=$(hex 24)
while [ "$app" = "$pg" ]; do app=$(hex 24); done
s3_access=$(hex 10)
s3_secret=$(hex 20)
cipher=$(hex 24)

# ask <key> <secret:0|1>: sets REPLY from INIT_<key>, a prompt, or empty.
ask() {
  local name="INIT_$1"
  REPLY=${!name:-}
  if [ -z "$REPLY" ] && [ "$interactive" -eq 1 ]; then
    if [ "$2" = 1 ]; then
      printf '%s (hidden, empty to skip): ' "$1" >&2
      IFS= read -rs REPLY || REPLY=
      echo >&2
    else
      printf '%s (empty to skip): ' "$1" >&2
      IFS= read -r REPLY || REPLY=
    fi
  fi
  if unsafe_value "$REPLY"; then
    die "the value for $1 has a space, quote, \$, backtick, newline or other character the shell would change; edit .env.prod by hand for it"
  fi
}

is_secret() {
  case $1 in *SECRET* | *PASSWORD* | *_KEY | *PASS) return 0 ;; *) return 1 ;; esac
}

if [ -z "$domain" ] && [ "$interactive" -eq 1 ]; then
  printf 'Domain (empty keeps the template value): ' >&2
  IFS= read -r domain || domain=
fi
case $domain in
  *[!A-Za-z0-9.-]*) die "domain must be a bare host name such as example.com" ;;
esac

if [ -z "$edge" ] && [ "$interactive" -eq 1 ]; then
  printf 'Behind the Cloudflare proxy (orange cloud)? [y/N]: ' >&2
  IFS= read -r answer || answer=
  case $answer in y | Y | yes | YES | Yes) edge=cloudflare ;; esac
fi

tmp=$(mktemp "${output}.XXXXXX")
trap 'rm -f "$tmp"' EXIT
pending=()

while IFS= read -r line || [ -n "$line" ]; do
  # The template's commented default becomes the chosen mode.
  if [ "$line" = "# EDGE_PROXY=none" ] && [ "$edge" = cloudflare ]; then
    echo "EDGE_PROXY=cloudflare" >>"$tmp"
    continue
  fi
  case $line in '' | '#'*)
    printf '%s\n' "$line" >>"$tmp"
    continue
    ;;
  esac
  case $line in *=*) ;; *)
    printf '%s\n' "$line" >>"$tmp"
    continue
    ;;
  esac
  key=${line%%=*}
  val=${line#*=}
  case $key in
    SESSION_SECRET) val=$session ;;
    POSTGRES_PASSWORD) val=$pg ;;
    APP_DB_PASSWORD) val=$app ;;
    S3_ACCESS_KEY) val=$s3_access ;;
    S3_SECRET_KEY) val=$s3_secret ;;
    BACKUP_CIPHER_PASS) val=$cipher ;;
    DATABASE_URL) val=${val/CHANGEME-openssl-rand-hex-24/$app} ;;
    MIGRATE_DATABASE_URL) val=${val/CHANGEME/$pg} ;;
    PUBLIC_BASE_URL) [ -z "$domain" ] || val=https://$domain ;;
    SITE_ADDRESS) [ -z "$domain" ] || val=$domain ;;
    *)
      case $val in
        *CHANGEME*)
          secret=0
          if is_secret "$key"; then secret=1; fi
          ask "$key" "$secret"
          if [ "$key" = IMAGE_TAG ] && [ -n "$REPLY" ]; then
            valid_tag "$REPLY" || die "IMAGE_TAG must be $tag_hint"
          fi
          if [ -n "$REPLY" ]; then val=$REPLY; else pending+=("$key"); fi
          ;;
      esac
      ;;
  esac
  printf '%s=%s\n' "$key" "$val" >>"$tmp"
done <"$example"

chmod 600 "$tmp"
if [ -e "$output" ]; then
  backup="$output.bak.$(date +%Y%m%d%H%M%S)"
  cp -p "$output" "$backup"
  chmod 600 "$backup"
  echo "init-env: kept the old file as $backup"
fi
mv "$tmp" "$output"
trap - EXIT
chmod 600 "$output"

echo "init-env: wrote $output (mode 600); secrets are not shown."
if [ ${#pending[@]} -gt 0 ]; then
  echo "init-env: still CHANGEME, fill by hand: ${pending[*]}"
fi
echo "init-env: verify with: deploy/init-env.sh --check $output"
