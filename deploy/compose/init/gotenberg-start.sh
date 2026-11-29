#!/bin/sh
# Gotenberg entrypoint (ASVS V13.2.1): render routes need HTTP basic auth with
# the password the `keys` service made; only /health stays open, and it
# answers nothing but up or down. Gotenberg reads the credentials from these
# two variables only, so they are set here, in this process alone, and never
# in the container's configured environment. Remote URL downloads are off:
# the worker sends every asset in the request.
set -eu
pw=$(cat "${GOTENBERG_KEYS_DIR:-/run/cre}/password" 2>/dev/null) || pw=
if [ -z "$pw" ]; then
  echo "gotenberg-start: the password file is missing or empty; did the keys service run?" >&2
  exit 1
fi
export GOTENBERG_API_BASIC_AUTH_USERNAME=cre GOTENBERG_API_BASIC_AUTH_PASSWORD="$pw"
unset pw
# TLS only (ASVS V12.3.3), with the certificate from the keys service.
exec gotenberg --api-enable-basic-auth --api-disable-download-from \
  --api-tls-cert-file "${GOTENBERG_KEYS_DIR:-/run/cre}/tls/tls.crt" \
  --api-tls-key-file "${GOTENBERG_KEYS_DIR:-/run/cre}/tls/tls.key" "$@"
