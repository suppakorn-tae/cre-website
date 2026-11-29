#!/bin/sh
# Stop early on a Docker that cannot run this stack.
# Docker Engine 27.4 with Compose 2.31 fails while it copies the secret files
# (uid 10001:10001) into the containers: "getent unable to find entry
# "10001:10001" in passwd database". Engine 28 or newer with Compose 2.32 or
# newer works.
set -eu
min_engine=28
min_compose_major=2
min_compose_minor=32

engine=$(docker version --format '{{.Server.Version}}' 2>/dev/null) || {
  echo "check-docker: cannot reach the Docker daemon" >&2
  exit 1
}
raw=$(docker compose version --short 2>/dev/null) || raw=
compose=$(printf '%s' "$raw" | sed 's/^v//; s/-.*//')
case "$compose" in
  [0-9]*.[0-9]*) ;;
  *)
    echo "check-docker: the Compose plugin (docker compose) is missing or did not answer; install Compose 2.32 or newer." >&2
    exit 1
    ;;
esac
echo "check-docker: Docker Engine $engine, Compose $compose"

case "$engine" in
  [0-9]*.[0-9]*) ;;
  *)
    echo "check-docker: cannot read the Docker Engine version ($engine)" >&2
    exit 1
    ;;
esac
e_major=${engine%%.*}
c_major=${compose%%.*}
c_rest=${compose#*.}
c_minor=${c_rest%%.*}

too_old() {
  echo "check-docker: $1 is too old for this stack." >&2
  echo "check-docker: need Docker Engine $min_engine or newer and Compose $min_compose_major.$min_compose_minor or newer; update Docker (Docker Desktop: Check for updates)." >&2
  exit 1
}
[ "$e_major" -ge "$min_engine" ] 2>/dev/null || too_old "Docker Engine $engine"
if [ "$c_major" -lt "$min_compose_major" ] 2>/dev/null ||
  { [ "$c_major" -eq "$min_compose_major" ] && [ "$c_minor" -lt "$min_compose_minor" ]; }; then
  too_old "Compose $compose"
fi
