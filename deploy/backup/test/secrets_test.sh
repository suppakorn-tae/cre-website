#!/bin/sh
# The backup container reads its secrets from files (ASVS V13.3.1, IO-287):
# load-secrets.sh sets NAME from NAME_FILE, and render-config.sh writes them
# into pgbackrest.conf. Without NAME_FILE (docker run --env-file, as in the
# restore runbook) the plain variables still work. POSIX sh, no docker.
#   sh deploy/backup/test/secrets_test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
render="$here/../render-config.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}
has() { if grep -qxF -- "$2" "$work/out.conf"; then ok "$1"; else fail "$1: no line $2"; fi; }

for n in s3_key s3_secret lock_key lock_secret cipher; do printf 'file-%s\n' "$n" >"$work/$n"; done
: >"$work/empty"

base="BACKUP_S3_ENDPOINT=https://s3.example.net BACKUP_S3_REGION=eu BACKUP_S3_BUCKET=b BACKUP_LOCK_S3_BUCKET=l"

# From files; an empty or missing lock key file falls back to the main key.
# shellcheck disable=SC2086 # $base is a list of assignments on purpose
if env -i PATH="$PATH" $base \
  BACKUP_S3_KEY_FILE="$work/s3_key" BACKUP_S3_SECRET_FILE="$work/s3_secret" \
  BACKUP_LOCK_S3_KEY_FILE="$work/empty" BACKUP_LOCK_S3_SECRET_FILE="$work/missing" \
  BACKUP_CIPHER_PASS_FILE="$work/cipher" sh "$render" "$work/out.conf" 2>"$work/err"; then
  ok "renders from files"
else
  fail "renders from files: $(cat "$work/err")"
fi
has "repo1 key from its file" "repo1-s3-key=file-s3_key"
has "repo1 secret from its file" "repo1-s3-key-secret=file-s3_secret"
has "cipher from its file" "repo1-cipher-pass=file-cipher"
has "an empty lock key file falls back to the main key" "repo2-s3-key=file-s3_key"
has "a missing lock secret file falls back to the main secret" "repo2-s3-key-secret=file-s3_secret"

# shellcheck disable=SC2086
env -i PATH="$PATH" $base BACKUP_S3_KEY_FILE="$work/s3_key" BACKUP_S3_SECRET_FILE="$work/s3_secret" \
  BACKUP_LOCK_S3_KEY_FILE="$work/lock_key" BACKUP_LOCK_S3_SECRET_FILE="$work/lock_secret" \
  BACKUP_CIPHER_PASS_FILE="$work/cipher" sh "$render" "$work/out.conf" 2>/dev/null
has "repo2 key from its own file" "repo2-s3-key=file-lock_key"

# Plain variables, as `docker run --env-file .env` in restore.md passes them.
# shellcheck disable=SC2086
if env -i PATH="$PATH" $base BACKUP_S3_KEY=plain-key BACKUP_S3_SECRET=plain-secret \
  BACKUP_CIPHER_PASS=plain-cipher sh "$render" "$work/out.conf" 2>"$work/err"; then
  ok "renders from plain variables"
else
  fail "renders from plain variables: $(cat "$work/err")"
fi
has "plain key kept" "repo1-s3-key=plain-key"

# A missing secret still stops it.
# shellcheck disable=SC2086
if env -i PATH="$PATH" $base BACKUP_S3_KEY_FILE="$work/s3_key" BACKUP_S3_SECRET_FILE="$work/s3_secret" \
  sh "$render" "$work/out.conf" 2>/dev/null; then
  fail "refuses a missing cipher passphrase"
else
  ok "refuses a missing cipher passphrase"
fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
