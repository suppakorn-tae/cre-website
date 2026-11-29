#!/bin/sh
# Valkey entrypoint: writes the ACL file from the passwords the `keys` service
# made, then starts Valkey through the image entrypoint (which drops to the
# valkey user). ASVS V13.2.1 and V13.2.2: no anonymous access, one user per
# service, each with the least it needs.
#
#   default      off: a client that does not sign in can run nothing
#   api          every key and channel (sessions, rate limits, codes, the
#                catalogue channel and the job queue), no admin or dangerous
#                commands (CONFIG, FLUSHALL, KEYS, DEBUG, MONITOR, SHUTDOWN...)
#   worker       only the job queue keys and channels (asynq:*), same commands
#   healthcheck  PING only; its password is made here at each start and never
#                leaves the container
#
# The ACL file and the health check password live on a tmpfs (/run/valkey),
# with only hashes of the service passwords in it.
set -eu
umask 077

keys=${VALKEY_KEYS_DIR:-/run/cre}
run=${VALKEY_RUN_DIR:-/run/valkey}

read_key() {
  v=$(cat "$keys/$1" 2>/dev/null) || v=
  if [ -z "$v" ]; then
    echo "valkey-start: $keys/$1 is missing or empty; did the keys service run?" >&2
    exit 1
  fi
  printf '%s' "$v"
}
sha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }

api=$(read_key api_password)
worker=$(read_key worker_password)
hc=$(od -An -vtx1 -N 24 /dev/urandom | tr -d ' \n')

mkdir -p "$run"
printf '%s' "$hc" >"$run/healthcheck"
cat >"$run/users.acl.tmp" <<EOF
user default off resetkeys resetchannels -@all
user api on #$(sha "$api") ~* &* +@all -@admin -@dangerous
user worker on #$(sha "$worker") resetkeys ~asynq:* resetchannels &asynq:* +@all -@admin -@dangerous
user healthcheck on #$(sha "$hc") resetkeys resetchannels -@all +ping
EOF
mv "$run/users.acl.tmp" "$run/users.acl"
# Valkey reads the ACL as the valkey user; the health check password stays
# root's (the health check runs as root).
chown valkey "$run" "$run/users.acl"
chmod 700 "$run"
chmod 400 "$run/users.acl"

exec docker-entrypoint.sh valkey-server --aclfile "$run/users.acl" "$@"
