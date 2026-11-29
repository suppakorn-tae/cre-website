#!/bin/sh
# One-shot `keys` service: makes the internal service credentials and the
# internal TLS certificates that no person needs to know (ASVS V13.2.1,
# V13.2.2, V13.3.1, V12.3.1, V12.3.3, V12.3.4). It runs before every other
# service on each `up` and changes nothing that is still good.
#
#   keys.sh             create what is missing, renew certificates that expire
#                       within 30 days, then hand out the copies
#   keys.sh rotate      make every password and secret new
#   keys.sh rotate-tls  make a new internal CA and new certificates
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
#   api/        valkey_password  s3_access_key  s3_secret_key  tls/  ca/
#   worker/     valkey_password  s3_access_key  s3_secret_key  gotenberg_password  ca/
#   web/        tls/  ca/
#   caddy/      ca/
#   migrate/    ca/
#   db/         tls/
#   valkey/     api_password  worker_password  tls/  ca/
#   gotenberg/  password  tls/  ca/
#   rustfs/     tls/ (as rustfs_cert.pem and rustfs_key.pem)  ca/
#   s3-init/    app_access_key  app_secret_key  mirror_access_key  mirror_secret_key  ca/
#   backup/     s3_access_key  s3_secret_key  (read-only mirror key)  ca/
#
# tls/ holds the service's own certificate and key (tls.crt, tls.key), ca/
# the internal CA certificate (ca.crt) that clients check servers against.
# The CA can sign only the service names below (an X.509 name constraint), so
# even its key could not vouch for any internet host.
#
# The passwords are random hex, so they need no escaping anywhere. Secrets
# that come from outside (SESSION_SECRET, database, SMTP, Google, the RustFS
# root key) stay in the env file and reach the services as compose secrets.
set -eu
umask 077

root=${KEYS_DIR:-/keys}
master=$root/.master

# Owners of each folder: the user each image runs as.
uid_app=10001      # api, worker, migrate (backend/Dockerfile)
uid_web=1000       # node in web/Dockerfile
uid_gotenberg=1001 # gotenberg/gotenberg:8
uid_rustfs=10001   # rustfs/rustfs (s3-init runs in this image too)
uid_pg=999         # postgres, also the backup jobs in the backup image
uid_valkey=999     # valkey; its start script reads the folder as root first
uid_root=0         # caddy

# Server names with a certificate. Keep in step with the CA name constraint.
servers="db valkey rustfs gotenberg api web"
ca_days=3650
leaf_days=825
renew_days=30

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

# folder <path> <uid>: a folder only that user can read, writable while we fill it.
folder() {
  mkdir -p "$1"
  chmod 700 "$1"
}
seal() {
  chown "$2" "$1"
  chmod 500 "$1"
}

# put <folder> <uid> <file> <master path>: copies one value, owned by uid, 0400.
put() {
  d=$root/$1
  folder "$d"
  cp "$master/$4" "$d/.$(basename "$3").tmp"
  chown "$2" "$d/.$(basename "$3").tmp"
  chmod 400 "$d/.$(basename "$3").tmp"
  mv "$d/.$(basename "$3").tmp" "$d/$3"
  seal "$d" "$2"
}

# put_in <folder> <sub> <uid> <file> <master path>: as put, into folder/sub.
put_in() {
  d=$root/$1
  folder "$d"
  folder "$d/$2"
  cp "$master/$5" "$d/$2/.$4.tmp"
  chown "$3" "$d/$2/.$4.tmp"
  chmod 400 "$d/$2/.$4.tmp"
  mv "$d/$2/.$4.tmp" "$d/$2/$4"
  seal "$d/$2" "$3"
  seal "$d" "$3"
}

rotate=0
rotate_tls=0
case "${1:-}" in
  '') ;;
  rotate) rotate=1 ;;
  rotate-tls) rotate_tls=1 ;;
  *)
    echo "keys: unknown argument: $1 (use rotate, rotate-tls or nothing)" >&2
    exit 2
    ;;
esac

mkdir -p "$master"
chmod 700 "$root" "$master"
changed=

# ---- passwords
gen valkey_api 24
gen valkey_worker 24
gen gotenberg 24
gen s3_app_key 10 keep
gen s3_app_secret 24
gen s3_mirror_key 10 keep
gen s3_mirror_secret 24

# ---- internal TLS
ca=$master/tls/ca
# fresh <cert> <days>: the certificate is still valid for that many days.
fresh() { openssl x509 -checkend $(($2 * 86400)) -noout -in "$1" >/dev/null 2>&1; }

# pair_ok <dir>: the CA key in the folder belongs to the CA certificate. The
# two files are replaced one after the other, so a crash in between would
# leave a mismatch; the next run sees it here and makes a new CA.
pair_ok() {
  [ -s "$1/ca.key" ] && [ -s "$1/ca.crt" ] &&
    [ "$(openssl x509 -in "$1/ca.crt" -noout -pubkey 2>/dev/null)" = "$(openssl pkey -in "$1/ca.key" -pubout 2>/dev/null)" ]
}

mkdir -p "$ca"
if [ "$rotate_tls" = 1 ] || ! fresh "$ca/ca.crt" 60 || ! pair_ok "$ca"; then
  # An X.509 name constraint limits only the name types it lists, so DNS is
  # permitted for the six services, every IP address is excluded, and email
  # and URI names are limited to a name that exists nowhere.
  constraints=
  for s in $servers; do constraints="$constraints${constraints:+,}permitted;DNS:$s"; done
  constraints="$constraints,excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0"
  constraints="$constraints,permitted;email:none.invalid,permitted;URI:none.invalid"
  openssl req -x509 -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    -days "$ca_days" -subj "/CN=cre internal CA" -keyout "$ca/ca.key.tmp" -out "$ca/ca.crt.tmp" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "nameConstraints=critical,$constraints" 2>/dev/null
  mv "$ca/ca.key.tmp" "$ca/ca.key"
  mv "$ca/ca.crt.tmp" "$ca/ca.crt"
  changed="$changed tls-ca"
fi

for s in $servers; do
  d=$master/tls/$s
  mkdir -p "$d"
  if [ -s "$d/tls.key" ] && fresh "$d/tls.crt" "$renew_days" &&
    openssl verify -CAfile "$ca/ca.crt" "$d/tls.crt" >/dev/null 2>&1; then
    continue
  fi
  printf 'subjectAltName=DNS:%s\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' \
    "$s" >"$d/ext"
  openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=$s" \
    -keyout "$d/tls.key" -out "$d/tls.csr" 2>/dev/null
  openssl x509 -req -in "$d/tls.csr" -CA "$ca/ca.crt" -CAkey "$ca/ca.key" \
    -set_serial "0x$(hex 16)" -days "$leaf_days" -extfile "$d/ext" -out "$d/tls.crt" 2>/dev/null
  rm -f "$d/tls.csr" "$d/ext"
  changed="$changed tls-$s"
done

# ---- hand out the copies
put api "$uid_app" valkey_password valkey_api
put api "$uid_app" s3_access_key s3_app_key
put api "$uid_app" s3_secret_key s3_app_secret

put worker "$uid_app" valkey_password valkey_worker
put worker "$uid_app" s3_access_key s3_app_key
put worker "$uid_app" s3_secret_key s3_app_secret
put worker "$uid_app" gotenberg_password gotenberg

put valkey "$uid_valkey" api_password valkey_api
put valkey "$uid_valkey" worker_password valkey_worker

put gotenberg "$uid_gotenberg" password gotenberg

put s3-init "$uid_rustfs" app_access_key s3_app_key
put s3-init "$uid_rustfs" app_secret_key s3_app_secret
put s3-init "$uid_rustfs" mirror_access_key s3_mirror_key
put s3-init "$uid_rustfs" mirror_secret_key s3_mirror_secret

put backup "$uid_pg" s3_access_key s3_mirror_key
put backup "$uid_pg" s3_secret_key s3_mirror_secret

# Each server's certificate and key.
for pair in api:$uid_app web:$uid_web db:$uid_pg valkey:$uid_valkey gotenberg:$uid_gotenberg; do
  s=${pair%%:*} uid=${pair#*:}
  put_in "$s" tls "$uid" tls.crt "tls/$s/tls.crt"
  put_in "$s" tls "$uid" tls.key "tls/$s/tls.key"
done
# RustFS looks for these two names in RUSTFS_TLS_PATH.
put_in rustfs tls "$uid_rustfs" rustfs_cert.pem tls/rustfs/tls.crt
put_in rustfs tls "$uid_rustfs" rustfs_key.pem tls/rustfs/tls.key

# The CA certificate for every client.
for pair in api:$uid_app worker:$uid_app web:$uid_web caddy:$uid_root migrate:$uid_app \
  valkey:$uid_valkey gotenberg:$uid_gotenberg rustfs:$uid_rustfs s3-init:$uid_rustfs backup:$uid_pg; do
  put_in "${pair%%:*}" ca "${pair#*:}" ca.crt tls/ca/ca.crt
done

if [ -n "$changed" ]; then
  echo "keys: made new:$changed"
  if [ "$rotate" = 1 ] || [ "$rotate_tls" = 1 ] || [ "$changed" != "${changed#* tls-}" ]; then
    echo "keys: restart the services to load them (docs/runbooks/deploy.md, Rotate the internal credentials)"
  fi
else
  echo "keys: all present, nothing changed"
fi
for s in $servers; do
  if ! fresh "$master/tls/$s/tls.crt" 60; then
    echo "keys: warning: the $s certificate expires within 60 days"
  fi
done
