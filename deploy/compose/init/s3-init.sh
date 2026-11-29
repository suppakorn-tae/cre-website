#!/bin/sh
# One-shot `s3-init` service (ASVS V13.2.2): with the RustFS root key, makes
# the bucket and two users that can reach only that bucket, then checks the
# app user works. Runs on every `up`; each step is safe to repeat. A rotated
# secret from the `keys` service replaces the old one (the access key stays),
# and any other user is removed, so an old key cannot outlive a rotation.
#
#   cre-app     api and worker: read, write and delete objects under
#               reports/ and exports/, list under those two prefixes. No other
#               bucket, no bucket creation or deletion, no admin API.
#   cre-mirror  the nightly reports mirror (backup): read reports/ and list it.
#
# The root key reaches only rustfs and this service, as compose secrets. It is
# passed to curl in a config on stdin, never on the command line.
set -eu
umask 077

ep=${S3_INIT_ENDPOINT:-http://rustfs:9000}
bucket=${S3_BUCKET:?set S3_BUCKET}
region=${S3_REGION:-us-east-1}
secrets=${S3_INIT_SECRETS_DIR:-/run/secrets}
keys=${S3_INIT_KEYS_DIR:-/run/cre}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

die() {
  echo "s3-init: $*" >&2
  exit 1
}
read_file() {
  v=$(cat "$1" 2>/dev/null) || v=
  [ -n "$v" ] || die "$1 is missing or empty"
  printf '%s' "$v"
}

root_ak=$(read_file "$secrets/s3_root_access_key")
root_sk=$(read_file "$secrets/s3_root_secret_key")
app_ak=$(read_file "$keys/app_access_key")
app_sk=$(read_file "$keys/app_secret_key")
mir_ak=$(read_file "$keys/mirror_access_key")
mir_sk=$(read_file "$keys/mirror_secret_key")
[ "$app_ak" != "$root_ak" ] || die "the app key must not be the root key"

# call <access key> <secret key> <method> <path> [curl args...]: prints the
# HTTP status; the body is in $tmp/body.
call() {
  ak=$1 sk=$2 method=$3 path=$4
  shift 4
  # S3_INIT_CURL_OPTS: extra curl options, split on spaces on purpose.
  # shellcheck disable=SC2086
  printf 'user = "%s:%s"\n' "$ak" "$sk" |
    curl -sS -K - --aws-sigv4 "aws:amz:$region:s3" ${S3_INIT_CURL_OPTS:-} \
      -o "$tmp/body" -w '%{http_code}' -X "$method" "$ep$path" "$@"
}
root() { call "$root_ak" "$root_sk" "$@"; }

# expect <what> <status> <allowed...>
expect() {
  what=$1 got=$2
  shift 2
  for want in "$@"; do
    [ "$got" = "$want" ] && return 0
  done
  die "$what answered HTTP $got: $(head -c 300 "$tmp/body")"
}

# The bucket (409: it is already there).
expect "create bucket $bucket" "$(root PUT "/$bucket")" 200 409

policy() { # policy <name> <json>
  printf '%s' "$2" >"$tmp/policy.json"
  expect "policy $1" "$(root PUT "/rustfs/admin/v3/add-canned-policy?name=$1" \
    -H 'Content-Type: application/json' --data-binary "@$tmp/policy.json")" 200
}
# urlenc <text>: percent-encodes everything but A-Z a-z 0-9 . _ ~ - (the keys
# we make are hex, but a user made by hand may have any character).
urlenc() {
  rest=$1 enc=
  while [ -n "$rest" ]; do
    c=${rest%"${rest#?}"}
    rest=${rest#?}
    case $c in
      [A-Za-z0-9._~-]) enc=$enc$c ;;
      *) enc=$enc$(printf '%%%02X' "'$c") ;;
    esac
  done
  printf '%s' "$enc"
}
user() { # user <access key> <secret key> <policy>
  printf '{"secretKey":"%s","status":"enabled"}' "$2" >"$tmp/user.json"
  expect "user for $3" "$(root PUT "/rustfs/admin/v3/add-user?accessKey=$(urlenc "$1")" \
    --data-binary "@$tmp/user.json")" 200
  expect "attach $3" "$(root PUT \
    "/rustfs/admin/v3/set-user-or-group-policy?policyName=$3&userOrGroup=$(urlenc "$1")&isGroup=false")" 200
}

# prune <access key>...: removes every user except the ones given and the root
# key (a key from an older `keys` volume, or one made by hand). RustFS 1.0.6
# does not list the root key as a user; the guard keeps it that way if a later
# version does. The list is a flat JSON object keyed by access key.
prune() {
  expect "list users" "$(root GET /rustfs/admin/v3/list-users)" 200
  users=$(grep -oE '"[^"]+":[[:space:]]*\{' "$tmp/body" | sed 's/^"\([^"]*\)".*/\1/' || true)
  # Access keys have no spaces, so splitting on whitespace is safe.
  for u in $users; do
    keep=0
    for k in "$root_ak" "$@"; do [ "$u" = "$k" ] && keep=1; done
    [ "$keep" = 1 ] && continue
    expect "remove user $u" "$(root DELETE "/rustfs/admin/v3/remove-user?accessKey=$(urlenc "$u")")" 200
    echo "s3-init: removed user $u"
  done
}

b="arn:aws:s3:::$bucket"
policy cre-app '{"Version":"2012-10-17","Statement":[
{"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject",
"s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],
"Resource":["'"$b"'/reports/*","'"$b"'/exports/*"]},
{"Effect":"Allow","Action":["s3:ListBucket"],"Resource":["'"$b"'"],
"Condition":{"StringLike":{"s3:prefix":["reports","reports/*","exports","exports/*"]}}},
{"Effect":"Allow","Action":["s3:GetBucketLocation","s3:ListBucketMultipartUploads"],
"Resource":["'"$b"'"]}]}'
policy cre-mirror '{"Version":"2012-10-17","Statement":[
{"Effect":"Allow","Action":["s3:GetObject"],"Resource":["'"$b"'/reports/*"]},
{"Effect":"Allow","Action":["s3:ListBucket"],"Resource":["'"$b"'"],
"Condition":{"StringLike":{"s3:prefix":["reports","reports/*"]}}},
{"Effect":"Allow","Action":["s3:GetBucketLocation"],"Resource":["'"$b"'"]}]}'

user "$app_ak" "$app_sk" cre-app
user "$mir_ak" "$mir_sk" cre-mirror
prune "$app_ak" "$mir_ak"

# The app user can reach the bucket and nothing more.
expect "app key listing reports/" "$(call "$app_ak" "$app_sk" GET "/$bucket?list-type=2&max-keys=1&prefix=reports/")" 200
expect "app key listing the whole bucket" "$(call "$app_ak" "$app_sk" GET "/$bucket?list-type=2&max-keys=1")" 403
expect "app key creating a bucket" "$(call "$app_ak" "$app_sk" PUT "/$bucket-s3-init-probe")" 403
echo "s3-init: bucket $bucket ready; users cre-app and cre-mirror set"
