#!/usr/bin/env bash
# Tests for deploy/init-env.sh. No docker, runs in a temp dir.
#   bash deploy/test/init_env_test.sh
# Never prints a secret: failures name the key only.
# shellcheck disable=SC2016
set -u
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../init-env.sh"
fails=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1

ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  fails=$((fails + 1))
}
# t <name> <condition...>: passes when the command succeeds.
t() {
  name=$1
  shift
  if "$@"; then ok "$name"; else bad "$name"; fi
}
get() { grep -m1 "^$1=" "$2" | cut -d= -f2-; } # get <key> <file>

# 1. non-interactive run
bash "$script" --non-interactive --domain example.com >out.txt 2>&1
t "init exits 0" test $? -eq 0
f=.env.prod
t "file exists" test -f $f
t "mode is 600" test "$(stat -c %a $f)" = 600

for spec in SESSION_SECRET:64 POSTGRES_PASSWORD:48 APP_DB_PASSWORD:48 S3_ACCESS_KEY:20 S3_SECRET_KEY:40 BACKUP_CIPHER_PASS:48; do
  k=${spec%%:*}
  n=${spec##*:}
  v=$(get "$k" $f)
  t "$k is $n hex chars" bash -c 'is_hex() { case $1 in "" | *[!0-9a-f]*) return 1 ;; esac; }; is_hex "$1" && [ "${#1}" -eq "$2" ]' _ "$v" "$n"
done
pg=$(get POSTGRES_PASSWORD $f)
app=$(get APP_DB_PASSWORD $f)
t "db passwords differ" test "$pg" != "$app"
t "BACKUP_CIPHER_PASS >= 16" test "${#pg}" -ge 16
t "DATABASE_URL has the app password" test "$(get DATABASE_URL $f)" = "postgres://cre_app:$app@db:5432/cre"
t "MIGRATE_DATABASE_URL has the owner password" test "$(get MIGRATE_DATABASE_URL $f)" = "postgres://cre_owner:$pg@db:5432/cre"
t "domain fills PUBLIC_BASE_URL" test "$(get PUBLIC_BASE_URL $f)" = https://example.com
t "domain fills SITE_ADDRESS" test "$(get SITE_ADDRESS $f)" = example.com
t "no CHANGEME left in generated keys" bash -c '! grep -E "^(SESSION_SECRET|POSTGRES_PASSWORD|APP_DB_PASSWORD|S3_ACCESS_KEY|S3_SECRET_KEY|BACKUP_CIPHER_PASS|DATABASE_URL|MIGRATE_DATABASE_URL)=.*CHANGEME" .env.prod'
t "input keys stay CHANGEME" bash -c 'grep -q "^SMTP_PASSWORD=CHANGEME" .env.prod'
t "project limit defaults to 3" test "$(get MAX_PROJECTS_PER_USER $f)" = 3
t "version limit defaults to 36" test "$(get MAX_VERSIONS_PER_PROJECT $f)" = 36
t "idle timeout defaults to 30m" test "$(get SESSION_IDLE_TIMEOUT $f)" = 30m
t "remembered idle timeout defaults to 7d" test "$(get REMEMBER_IDLE_TIMEOUT $f)" = 7d
t "comments kept" bash -c 'grep -q "^# Production template" .env.prod'

# 2. no secret in the output
leak=0
for s in "$pg" "$app" "$(get SESSION_SECRET $f)" "$(get S3_SECRET_KEY $f)" "$(get BACKUP_CIPHER_PASS $f)"; do
  if grep -qF -- "$s" out.txt; then leak=1; fi
done
t "output shows no secret" test $leak -eq 0

# 3. refuses to overwrite, keeps the file
cp $f before.env
bash "$script" --non-interactive >out2.txt 2>&1
t "refuses to overwrite" test $? -ne 0
t "refusal leaves file as is" cmp -s $f before.env

# 4. --check fails on CHANGEME, names key not value
bash "$script" --check $f >chk.txt 2>&1
t "check fails on leftover CHANGEME" test $? -eq 1
t "check names SMTP_PASSWORD" grep -q "SMTP_PASSWORD is still CHANGEME" chk.txt

# 5. --force keeps a backup, new secrets
bash "$script" --non-interactive --force >out3.txt 2>&1
t "force exits 0" test $? -eq 0
t "backup written" test "$(find . -maxdepth 1 -name '.env.prod.bak.*' | wc -l)" -eq 1
t "backup is mode 600" test "$(stat -c %a .env.prod.bak.* | sort -u)" = 600
t "backup is the old file" cmp -s .env.prod.bak.* before.env
t "force makes new secrets" test "$(get APP_DB_PASSWORD $f)" != "$app"
t "file is 600 after force" test "$(stat -c %a $f)" = 600

# 6. --check passes on a complete file (answers come from INIT_<KEY>)
env INIT_IMAGE_REGISTRY=ghcr.io/o/r INIT_IMAGE_TAG=0123456789012345678901234567890123456789 \
  INIT_ACME_EMAIL=ops@example.com INIT_GOOGLE_CLIENT_ID=id.apps.googleusercontent.com \
  INIT_GOOGLE_CLIENT_SECRET=gs INIT_SMTP_USER=u INIT_SMTP_PASSWORD=p \
  INIT_BACKUP_S3_ENDPOINT=https://s3.example.net INIT_BACKUP_S3_REGION=eu \
  INIT_BACKUP_S3_BUCKET=b INIT_BACKUP_LOCK_S3_BUCKET=l INIT_BACKUP_S3_KEY=k \
  INIT_BACKUP_S3_SECRET=s bash "$script" --non-interactive --force --output full.env >out4.txt 2>&1
t "full run exits 0" test $? -eq 0
t "no CHANGEME left in full file" bash -c "! grep -v \"^#\" full.env | grep -q CHANGEME"
bash "$script" --check full.env >chk2.txt 2>&1
t "check passes on a complete file" test $? -eq 0

# 7. --check rules
mk() { # mk <name> <sed expr>: copy full.env, edit, chmod 600
  sed "$2" full.env >"$1"
  chmod 600 "$1"
}
rule() { # rule <name> <sed expr> <expected message>
  mk "r_$1.env" "$2"
  bash "$script" --check "r_$1.env" >"r_$1.txt" 2>&1
  t "check fails: $1" test $? -eq 1
  t "check says: $1" grep -q -- "$3" "r_$1.txt"
}
apw=$(get APP_DB_PASSWORD full.env)
ppw=$(get POSTGRES_PASSWORD full.env)
rule equal "s/^APP_DB_PASSWORD=.*/APP_DB_PASSWORD=$ppw/" "are equal"
rule escaping "s/^APP_DB_PASSWORD=.*/APP_DB_PASSWORD=ab@c\\/d/" "URL escaping"
rule url-mismatch "s/^DATABASE_URL=.*/DATABASE_URL=postgres:\\/\\/cre_app:other@db:5432\\/cre/" "DATABASE_URL does not"
rule migrate-mismatch "s/^MIGRATE_DATABASE_URL=.*/MIGRATE_DATABASE_URL=postgres:\\/\\/cre_owner:other@db:5432\\/cre/" "MIGRATE_DATABASE_URL does not"
rule sslmode-disable "s/^\(DATABASE_URL=.*\)$/\1?sslmode=disable/" "DATABASE_URL sets sslmode"
rule sslmode-twice "s/^\(DATABASE_URL=.*\)$/\1?sslmode=disable\&sslmode=verify-full/" "DATABASE_URL sets sslmode"
rule sslmode-after-option "s/^\(MIGRATE_DATABASE_URL=.*\)$/\1?application_name=x\&sslmode=require/" "MIGRATE_DATABASE_URL sets sslmode"
mk r_ssl_ok.env "s/^\(DATABASE_URL=.*\)$/\1?sslmode=verify-full/"
bash "$script" --check r_ssl_ok.env >/dev/null 2>&1
t "check accepts sslmode=verify-full" test $? -eq 0
rule short-session "s/^SESSION_SECRET=.*/SESSION_SECRET=abc/" "SESSION_SECRET is shorter"
rule short-cipher "s/^BACKUP_CIPHER_PASS=.*/BACKUP_CIPHER_PASS=abc/" "BACKUP_CIPHER_PASS is shorter"
rule idle-typo "s/^SESSION_IDLE_TIMEOUT=.*/SESSION_IDLE_TIMEOUT=30min/" "SESSION_IDLE_TIMEOUT is not a duration"
# An .env.prod from before the idle keys existed still passes: compose
# supplies the defaults (30m, 7d) when a key is missing or empty.
mk r_idle_missing.env "/^\(SESSION\|REMEMBER\)_IDLE_TIMEOUT=/d"
t "idle keys are gone from the old file" bash -c '! grep -q IDLE_TIMEOUT r_idle_missing.env'
bash "$script" --check r_idle_missing.env >r_idle_missing.txt 2>&1
t "check passes without the idle keys" test $? -eq 0
mk r_idle_empty.env "s/^\(SESSION\|REMEMBER\)_IDLE_TIMEOUT=.*/\1_IDLE_TIMEOUT=/"
bash "$script" --check r_idle_empty.env >r_idle_empty.txt 2>&1
t "check passes with empty idle keys" test $? -eq 0
rule idle-typo-remember "s/^REMEMBER_IDLE_TIMEOUT=.*/REMEMBER_IDLE_TIMEOUT=7days/" "REMEMBER_IDLE_TIMEOUT is not a duration"
chmod 644 r_equal.env
bash "$script" --check r_equal.env >chk3.txt 2>&1
t "check fails on loose mode" grep -q "want 600 or 400" chk3.txt
t "check output shows no password" bash -c '! grep -qF -- "$1" chk3.txt r_*.txt' _ "$apw"

# 7a. IMAGE_TAG: the rule deploy.sh applies (version, pre-release, 40-char SHA)
good_sha=0123456789abcdef0123456789abcdef01234567
for tag in v1.4.0 v2.0.0-rc.1 "$good_sha"; do
  mk r_tag_ok.env "s/^IMAGE_TAG=.*/IMAGE_TAG=$tag/"
  bash "$script" --check r_tag_ok.env >/dev/null 2>&1
  t "check accepts IMAGE_TAG=$tag" test $? -eq 0
  rm -rf tg && mkdir tg
  bash "$script" --non-interactive --image-tag "$tag" --output tg/o.env >/dev/null 2>&1
  t "--image-tag accepts $tag" test $? -eq 0
  t "--image-tag writes $tag" test "$(get IMAGE_TAG tg/o.env)" = "$tag"
done
for tag in latest main feature/x 0123456 v1.4 1.4.0 "$good_sha-dirty" "${good_sha}0"; do
  safe=${tag//\//_}
  mk "r_tag_$safe.env" "s|^IMAGE_TAG=.*|IMAGE_TAG=$tag|"
  bash "$script" --check "r_tag_$safe.env" >"r_tag_$safe.txt" 2>&1
  t "check refuses IMAGE_TAG=$tag" test $? -eq 1
  t "check names IMAGE_TAG for $tag" grep -q "IMAGE_TAG is not" "r_tag_$safe.txt"
  rm -rf tg && mkdir tg
  bash "$script" --non-interactive --image-tag "$tag" --output tg/o.env >tg/out.txt 2>&1
  t "--image-tag refuses $tag" test $? -eq 2
  t "--image-tag refuses $tag: writes no file" test -z "$(find tg -name 'o.env*')"
  rm -rf tg && mkdir tg
  env "INIT_IMAGE_TAG=$tag" bash "$script" --non-interactive --output tg/o.env >tg/out.txt 2>&1
  t "INIT_IMAGE_TAG refuses $tag" test $? -eq 2
done
rule tag-empty "s/^IMAGE_TAG=.*/IMAGE_TAG=/" "IMAGE_TAG is missing"

# 7b. unsafe values: LF, CR, and what the shell would change
reject() { # reject <name> <key> <value> [flag]: init must fail, name the key, write nothing
  rm -rf rej && mkdir rej
  if [ -n "${4:-}" ]; then
    bash "$script" --non-interactive "$4" "$3" --output rej/o.env >"rej/out.txt" 2>&1
  else
    env "INIT_$2=$3" bash "$script" --non-interactive --output rej/o.env >"rej/out.txt" 2>&1
  fi
  t "rejects $1" test $? -ne 0
  t "rejects $1: names the key" grep -q "$2" rej/out.txt
  t "rejects $1: writes no file" test -z "$(find rej -name 'o.env*')"
  t "rejects $1: does not echo the value" bash -c '! grep -qF -- "$1" rej/out.txt' _ "$3"
}
reject "LF in env value" GOOGLE_CLIENT_SECRET $'x\nSESSION_SECRET=evil'
reject "LF in flag" ACME_EMAIL $'x\nSESSION_SECRET=evil' --acme-email
reject "CR in env value" GOOGLE_CLIENT_SECRET $'x\rSESSION_SECRET=evil'
reject "CR in flag" ACME_EMAIL $'x\rSESSION_SECRET=evil' --acme-email
reject "dollar" SMTP_PASSWORD 'ab$HOME'
reject "backtick" SMTP_PASSWORD 'ab`id`'
reject "space" SMTP_USER 'a b'
reject "semicolon" SMTP_USER 'a;b'
reject "quote" SMTP_USER "a'b"
mk r_unsafe.env 's/^SMTP_PASSWORD=.*/SMTP_PASSWORD=a$b/'
bash "$script" --check r_unsafe.env >r_unsafe.txt 2>&1
t "check fails on an unsafe value" test $? -eq 1
t "check names the unsafe key" grep -q "SMTP_PASSWORD has a character" r_unsafe.txt
for m in 640 700 644; do
  cp full.env r_mode.env
  chmod $m r_mode.env
  bash "$script" --check r_mode.env >r_mode.txt 2>&1
  t "check fails on mode $m" test $? -eq 1
done
cp full.env r_mode.env
chmod 400 r_mode.env
bash "$script" --check r_mode.env >r_mode.txt 2>&1
t "check accepts mode 400" test $? -eq 0
chmod 600 r_mode.env
bash "$script" --check r_mode.env >r_mode.txt 2>&1
t "check accepts mode 600" test $? -eq 0

# 7c. EDGE_PROXY (IO-245): none by default, cloudflare on request, and in
# cloudflare mode the Origin CA files are checked (paths only, never contents).
t "template has EDGE_PROXY commented, so none is the default" bash -c '! grep -q "^EDGE_PROXY=" full.env && grep -q "^# EDGE_PROXY=none" full.env'
bash "$script" --check full.env >/dev/null 2>&1
t "check passes without EDGE_PROXY (an old .env.prod)" test $? -eq 0
for mode in none NONE cloudflare Cloudflare; do
  mk r_edge_ok.env "s/^# EDGE_PROXY=none/EDGE_PROXY=$mode/"
  echo "CLOUDFLARE_ORIGIN_DIR=/nonexistent" >>r_edge_ok.env
  bash "$script" --check r_edge_ok.env >r_edge_ok.txt 2>&1
  case $mode in
    none | NONE) t "check accepts EDGE_PROXY=$mode without any file" test $? -eq 0 ;;
    *) t "check wants the origin files for EDGE_PROXY=$mode" grep -q "origin.pem is missing" r_edge_ok.txt ;;
  esac
done
rule edge-typo "s/^# EDGE_PROXY=none/EDGE_PROXY=cloudflared/" "EDGE_PROXY is not none or cloudflare"

# A real certificate and key, so the checks can tell them apart.
mkdir -p cfo other
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=example.com \
  -addext "subjectAltName=DNS:example.com,DNS:*.example.com" \
  -keyout cfo/origin.key -out cfo/origin.pem >/dev/null 2>&1
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=other.test \
  -keyout other/origin.key -out other/origin.pem >/dev/null 2>&1
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=example.com \
  -addext "subjectAltName=DNS:example.com" -keyout other/old.key -out other/old.pem >/dev/null 2>&1
chmod 600 cfo/origin.key other/origin.key
mk r_cf.env "s/^# EDGE_PROXY=none/EDGE_PROXY=cloudflare/; s/^SITE_ADDRESS=.*/SITE_ADDRESS=example.com/"
cf_check() { # cf_check <dir>: --check with that origin folder
  { cat r_cf.env; echo "CLOUDFLARE_ORIGIN_DIR=$1"; } >r_cf_try.env
  chmod 600 r_cf_try.env
  bash "$script" --check r_cf_try.env >cf_chk.txt 2>&1
}
cf_check "$PWD/cfo"
t "cloudflare: a matching certificate and key pass" test $? -eq 0
cf_check cfo
t "cloudflare: a relative folder is relative to deploy/compose, not here" grep -q "origin.pem is missing" cf_chk.txt
cf_check "$PWD/cfo"
t "cloudflare: CLOUDFLARE_ORIGIN_DIR in the env file is used" test $? -eq 0
mkdir -p nokey && cp cfo/origin.pem nokey/
cf_check "$PWD/nokey"
t "cloudflare: a missing key fails" grep -q "origin.key is missing" cf_chk.txt
mkdir -p nopem && cp cfo/origin.key nopem/
cf_check "$PWD/nopem"
t "cloudflare: a missing certificate fails" grep -q "origin.pem is missing" cf_chk.txt
mkdir -p loose && cp cfo/origin.* loose/ && chmod 644 loose/origin.key
cf_check "$PWD/loose"
t "cloudflare: a key with mode 644 fails" grep -q "origin.key mode is 644" cf_chk.txt
mkdir -p mix && cp cfo/origin.pem mix/ && cp other/origin.key mix/ && chmod 600 mix/origin.key
cf_check "$PWD/mix"
t "cloudflare: a key that is not the certificate's fails" grep -q "is not the key of" cf_chk.txt
mkdir -p wrong && cp other/origin.* wrong/ && chmod 600 wrong/origin.key
cf_check "$PWD/wrong"
t "cloudflare: a certificate for another host fails" grep -q "does not cover example.com" cf_chk.txt
mkdir -p junk && echo junk >junk/origin.pem && cp cfo/origin.key junk/
cf_check "$PWD/junk"
t "cloudflare: a file that is no certificate fails" grep -q "is not a PEM certificate" cf_chk.txt
t "cloudflare: the check prints no key material" bash -c '! grep -q "PRIVATE KEY" cf_chk.txt'

# --edge-proxy / INIT_EDGE_PROXY write the mode.
rm -rf ed && mkdir ed
bash "$script" --non-interactive --edge-proxy cloudflare --output ed/o.env >ed/out.txt 2>&1
t "--edge-proxy cloudflare exits 0" test $? -eq 0
t "--edge-proxy cloudflare writes EDGE_PROXY=cloudflare" test "$(get EDGE_PROXY ed/o.env)" = cloudflare
t "--edge-proxy cloudflare keeps CLOUDFLARE_ORIGIN_DIR commented" bash -c '! grep -q "^CLOUDFLARE_ORIGIN_DIR=" ed/o.env && grep -q "^# CLOUDFLARE_ORIGIN_DIR=" ed/o.env'
t "--edge-proxy cloudflare writes it once" test "$(grep -c '^EDGE_PROXY=' ed/o.env)" -eq 1
bash "$script" --non-interactive --edge-proxy none --output ed/n.env >ed/out.txt 2>&1
t "--edge-proxy none leaves the template line" bash -c '! grep -q "^EDGE_PROXY=" ed/n.env && grep -q "^# EDGE_PROXY=none" ed/n.env'
env INIT_EDGE_PROXY=cloudflare bash "$script" --non-interactive --output ed/e.env >ed/out.txt 2>&1
t "INIT_EDGE_PROXY=cloudflare writes the mode" test "$(get EDGE_PROXY ed/e.env)" = cloudflare
bash "$script" --non-interactive --edge-proxy proxied --output ed/x.env >ed/out.txt 2>&1
t "--edge-proxy refuses another value" test $? -eq 2
t "--edge-proxy refusal writes no file" test ! -e ed/x.env
env INIT_EDGE_PROXY=on bash "$script" --non-interactive --output ed/y.env >ed/out.txt 2>&1
t "INIT_EDGE_PROXY refuses another value" test $? -eq 2

# 8. unknown flag and missing file
bash "$script" --nope >/dev/null 2>&1
t "unknown flag fails" test $? -eq 2
bash "$script" --check missing.env >/dev/null 2>&1
t "check on a missing file fails" test $? -ne 0

# 9. xtrace cannot leak: set -x in the caller does not reach the script's secrets
bash -x "$script" --non-interactive --force --output x.env >xtrace.txt 2>&1
t "script does not trace secrets" bash -c '! grep -qF -- "$1" xtrace.txt' _ "$(get APP_DB_PASSWORD x.env)"

if [ "$fails" -gt 0 ]; then
  echo "$fails failure(s)"
  exit 1
fi
echo "all passed"
