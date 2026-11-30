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
# duration <name> <value>: exits unless value is a positive Go duration such
# as 90s, 2m or 1m30s.
duration() {
  if ! printf '%s\n' "$2" | grep -Eq '^([0-9]+(\.[0-9]+)?(ms|s|m|h))+$' ||
    ! printf '%s\n' "$2" | grep -q '[1-9]'; then
    echo "gotenberg-start: $1=\"$2\" is not a positive duration such as 90s or 2m" >&2
    exit 1
  fi
}
# How long Gotenberg lets one render run before it answers 504. Its own
# default is 30s, too short for a small host. Keep it under the worker's
# PDF_TIMEOUT so Gotenberg answers first.
api_timeout=${GOTENBERG_API_TIMEOUT:-90s}
duration GOTENBERG_API_TIMEOUT "$api_timeout"
# How long Chromium may take to start, at boot and on each automatic restart
# (every 100 renders). Its own default is 20s; on a small host the first start
# took over 30s, so the render failed with "process first start: context
# deadline exceeded" and the retry hit "browser start already in progress".
start_timeout=${GOTENBERG_CHROMIUM_START_TIMEOUT:-90s}
duration GOTENBERG_CHROMIUM_START_TIMEOUT "$start_timeout"
# How long Gotenberg waits for its modules (Chromium, started at boot) before
# its API starts. Its own default is 30s: with a slower Chromium start it
# exited with "[FATAL] starting api: waiting for modules readiness: context
# done while waiting for Chromium to be ready". Keep it above
# GOTENBERG_CHROMIUM_START_TIMEOUT.
api_start_timeout=${GOTENBERG_API_START_TIMEOUT:-120s}
duration GOTENBERG_API_START_TIMEOUT "$api_start_timeout"
# TLS only (ASVS V12.3.3), with the certificate from the keys service.
exec gotenberg --api-enable-basic-auth --api-disable-download-from \
  --api-timeout "$api_timeout" \
  --chromium-auto-start --chromium-start-timeout "$start_timeout" \
  --api-start-timeout "$api_start_timeout" \
  --api-tls-cert-file "${GOTENBERG_KEYS_DIR:-/run/cre}/tls/tls.crt" \
  --api-tls-key-file "${GOTENBERG_KEYS_DIR:-/run/cre}/tls/tls.key" "$@"
