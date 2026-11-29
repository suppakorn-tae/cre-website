#!/bin/sh
# One-shot `keys` service: makes the internal service credentials that no
# person needs to know (ASVS V13.2.1, V13.2.2, V13.3.1). It runs before every
# other service on each `up` and changes nothing that already exists.
#
#   keys.sh            create what is missing, then hand out the copies
#   keys.sh rotate     make every secret new, then hand out the copies
#
# The RustFS access keys (the user names) are made once and never rotated:
# `s3-init` replaces the secret of an existing user, which ends the old one at
# once, while a new access key would leave the old user valid.
#
# The master copy of each value sits in /keys/.master (this service only).
# Each consumer mounts only its own folder of the same volume (a compose
# volume subpath), read only, so the api cannot read the worker's password
# and Gotenberg sees only its own:
#
#   api/        valkey_password  s3_access_key  s3_secret_key
#   worker/     valkey_password  s3_access_key  s3_secret_key  gotenberg_password
#   valkey/     api_password  worker_password
#   gotenberg/  password
#   s3-init/    app_access_key  app_secret_key  mirror_access_key  mirror_secret_key
#   backup/     s3_access_key  s3_secret_key  (read only key for the reports mirror)
#
# The values are random hex, so they need no escaping anywhere. Secrets that
# come from outside (SESSION_SECRET, database, SMTP, Google, the RustFS root
# key) stay in the env file and reach the services as compose secrets.
set -eu
umask 077

root=${KEYS_DIR:-/keys}
master=$root/.master

# Owners of each folder: the user each image runs as.
uid_app=10001       # api, worker (backend/Dockerfile)
uid_gotenberg=1001  # gotenberg/gotenberg:8
uid_rustfs=10001    # rustfs/rustfs (s3-init runs in this image)
uid_root=0          # valkey reads its folder as root before it drops to valkey
uid_backup=999      # the reports mirror runs as postgres in the backup image

hex() { od -An -vtx1 -N "$1" /dev/urandom | tr -d ' \n'; }

# gen <name> <bytes> [keep]: makes the master value once, and again on rotate
# unless "keep" is given.
gen() {
  f=$master/$1
  if { [ "$rotate" = 1 ] && [ "${3:-}" != keep ]; } || [ ! -s "$f" ]; then
    hex "$2" >"$f.tmp"
    mv "$f.tmp" "$f"
    changed="$changed $1"
  fi
}

# put <folder> <uid> <file> <master name>: copies one value, owned by uid, 0400.
put() {
  d=$root/$1
  mkdir -p "$d"
  chmod 700 "$d"
  cp "$master/$4" "$d/.$3.tmp"
  chown "$2" "$d/.$3.tmp"
  chmod 400 "$d/.$3.tmp"
  mv "$d/.$3.tmp" "$d/$3"
  chown "$2" "$d"
  chmod 500 "$d"
}

rotate=0
case "${1:-}" in
  '') ;;
  rotate) rotate=1 ;;
  *)
    echo "keys: unknown argument: $1 (use rotate or nothing)" >&2
    exit 2
    ;;
esac

mkdir -p "$master"
chmod 700 "$root" "$master"
changed=
gen valkey_api 24
gen valkey_worker 24
gen gotenberg 24
gen s3_app_key 10 keep
gen s3_app_secret 24
gen s3_mirror_key 10 keep
gen s3_mirror_secret 24

put api "$uid_app" valkey_password valkey_api
put api "$uid_app" s3_access_key s3_app_key
put api "$uid_app" s3_secret_key s3_app_secret

put worker "$uid_app" valkey_password valkey_worker
put worker "$uid_app" s3_access_key s3_app_key
put worker "$uid_app" s3_secret_key s3_app_secret
put worker "$uid_app" gotenberg_password gotenberg

put valkey "$uid_root" api_password valkey_api
put valkey "$uid_root" worker_password valkey_worker

put gotenberg "$uid_gotenberg" password gotenberg

put s3-init "$uid_rustfs" app_access_key s3_app_key
put s3-init "$uid_rustfs" app_secret_key s3_app_secret
put s3-init "$uid_rustfs" mirror_access_key s3_mirror_key
put s3-init "$uid_rustfs" mirror_secret_key s3_mirror_secret

put backup "$uid_backup" s3_access_key s3_mirror_key
put backup "$uid_backup" s3_secret_key s3_mirror_secret

if [ -n "$changed" ]; then
  echo "keys: made new:$changed"
  if [ "$rotate" = 1 ]; then
    echo "keys: restart valkey, gotenberg, api, worker and backup to use them (see docs/runbooks/deploy.md)"
  fi
else
  echo "keys: all present, nothing changed"
fi
