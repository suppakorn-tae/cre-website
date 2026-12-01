#!/bin/sh
# all() takes command strings that it evaluates later:
# shellcheck disable=SC2016
# Tests for deploy/install.sh (IO-245). POSIX sh, no docker, no root: fakes
# for docker, sudo, curl, id, timedatectl, systemctl, getent and hostname on
# PATH log each call. Answers are piped in with INSTALL_FORCE_PROMPT=1.
#   sh deploy/test/install_test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}
check() {
  name=$1
  shift
  if "$@"; then ok "$name"; else fail "$name: exit $code: $out"; fi
}
all() { # all <command...>: every command string succeeds
  for c in "$@"; do eval "$c" || return 1; done
}
said() { printf '%s' "$out" | grep -q -- "$1"; }
logged() { grep -q -- "$1" "$work/calls.log"; }

mkdir "$work/bin" "$work/home"
# docker is installed only once the fake get-docker.sh ran (or STUB_DOCKER=1).
cat >"$work/docker.real" <<'EOF'
#!/bin/sh
echo "docker $*" >>"$CALLS"
case "$1" in
  version) echo 29.0.0 ;;
  compose) echo 2.40.0 ;;
  login) echo "Login Succeeded" ;;
esac
EOF
cat >"$work/bin/curl" <<'EOF'
#!/bin/sh
echo "curl $*" >>"$CALLS"
for a in "$@"; do [ "$prev" = -o ] && out=$a; prev=$a; done
printf '#!/bin/sh\ncp "%s" "%s/docker" && chmod +x "%s/docker"\n' "$WORK/docker.real" "$WORK/bin" "$WORK/bin" >"$out"
EOF
cat >"$work/bin/sudo" <<'EOF'
#!/bin/sh
echo "sudo $*" >>"$CALLS"
case "$1" in usermod | timedatectl | systemctl) exit 0 ;; esac
exec "$@"
EOF
cat >"$work/bin/id" <<'EOF'
#!/bin/sh
case "$1" in
  -u) echo 1000 ;;
  -un) echo deploy ;;
  -nG) echo "deploy ${STUB_GROUPS:-}" ;;
esac
EOF
cat >"$work/bin/timedatectl" <<'EOF'
#!/bin/sh
echo "timedatectl $*" >>"$CALLS"
[ "$1" != show ] || echo "${STUB_NTP:-no}"
EOF
cat >"$work/bin/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >>"$CALLS"
EOF
cat >"$work/bin/getent" <<'EOF'
#!/bin/sh
[ -z "${STUB_DNS:-}" ] || echo "$STUB_DNS STREAM $3"
EOF
cat >"$work/bin/hostname" <<'EOF'
#!/bin/sh
echo "${STUB_ADDR:-203.0.113.7} 172.17.0.1"
EOF
chmod +x "$work/bin/"* "$work/docker.real"
# The host's tools without its docker, so "docker missing" is real.
mkdir "$work/sys"
for f in /usr/local/bin/* /usr/bin/* /bin/*; do
  b=${f##*/}
  [ "$b" != docker ] && [ ! -e "$work/sys/$b" ] && ln -s "$f" "$work/sys/$b" 2>/dev/null
done
P="$work/bin:$work/sys"

# A clone with the deploy files of this checkout.
srv=$work/srv
mkdir -p "$srv"
git -C "$srv" init -q
cp -R "$repo/deploy" "$srv/deploy"
envf=$srv/.env.prod
init_vars="INIT_IMAGE_REGISTRY=ghcr.io/acme/cre INIT_IMAGE_TAG=v1.0.0 INIT_ACME_EMAIL=ops@example.com
INIT_GOOGLE_CLIENT_ID=id.apps.googleusercontent.com INIT_GOOGLE_CLIENT_SECRET=gs
INIT_SMTP_USER=u INIT_SMTP_PASSWORD=p"

# inst <answers> <extra env...> -- <install.sh args...>
inst() {
  answers=$1
  shift
  envs=
  while [ "$1" != -- ]; do
    envs="$envs $1"
    shift
  done
  shift
  : >"$work/calls.log"
  # shellcheck disable=SC2086
  out=$(cd "$srv" && printf '%b' "$answers" | env -i PATH="$P" HOME="$work/home" \
    CALLS="$work/calls.log" WORK="$work" CRE_JOURNALD_CONF="$work/journald/60-cre.conf" \
    INSTALL_FORCE_PROMPT=1 $envs sh deploy/install.sh "$@" 2>&1)
  code=$?
}

# 1. Help, the manual mode and the list run nothing.
inst '' -- --help
check "help: exit 0, lists steps and modes" all '[ "$code" = 0 ]' 'said "\-\-manual"' 'said "checklist"'
inst '' -- --manual
check "manual: every step, nothing run" all '[ "$code" = 0 ]' 'said "12. Staging acceptance"' \
  'said "get.docker.com"' 'said "BACKUP_ENABLED=false"' '[ ! -s "$work/calls.log" ]'
check "manual: covers both proxy modes" all 'said "EDGE_PROXY=none"' 'said "EDGE_PROXY=cloudflare"' 'said "Full (strict)"' \
  'said "Authenticated Origin Pulls"' 'said "origin.key"' 'said "Let.s Encrypt"'
inst '' -- --list
check "list: shows the steps" all '[ "$code" = 0 ]' 'said "1. docker"' 'said "12. checklist"'
inst '' -- --step nope
check "unknown step: exit 1" all '[ "$code" = 1 ]' 'said "no step"'

# 2. Without a terminal and without --yes nothing runs.
out=$(cd "$srv" && env -i PATH="$P" HOME="$work/home" CALLS="$work/calls.log" WORK="$work" \
  sh deploy/install.sh </dev/null 2>&1)
code=$?
check "no terminal: asks for one, runs nothing" all '[ "$code" = 0 ]' 'said "no terminal"' '! logged "^sudo"'

# 3. Docker missing: download, read, decline the run.
inst 'y\nn\n' -- --step docker
check "docker missing: downloads the official script" all '[ "$code" = 0 ]' 'logged "curl -fsSL https://get.docker.com"'
check "docker missing: no means no sudo" all '! logged "^sudo"' 'said "sudo sh "'
# Accept the run: Docker is installed, then the user joins the docker group.
inst 'y\ny\ny\n' -- --step docker
check "docker install: runs the script as root" logged "^sudo sh "
check "docker install: adds the user to the docker group" all 'logged "^sudo usermod -aG docker deploy"' 'said "Log out"'
check "docker install: stops for a new login" [ "$code" = 0 ]
# Declining the group stops with the commands.
inst 'n\n' -- --step docker
check "docker group declined: no usermod" all '[ "$code" = 0 ]' '! logged "usermod"' 'said "usermod -aG docker"'
# In the group with a good Docker: the step passes check-docker.
inst '' STUB_GROUPS=docker -- --step docker
check "docker ready: check-docker passes" all '[ "$code" = 0 ]' 'said "Docker Engine 29.0.0, Compose 2.40.0"' '! logged "^sudo"'
inst '' STUB_GROUPS=docker -- --list
check "list: docker done" said "✓  1. docker"

# 4. Clock: turn on NTP on a yes; nothing on a no.
inst 'y\n' -- --step clock
check "clock: set-ntp through sudo" all '[ "$code" = 0 ]' 'logged "^sudo timedatectl set-ntp true"'
inst 'n\n' -- --step clock
check "clock: no runs nothing" all '! logged "^sudo"'

# 5. Registry: public images need nothing; private ones run docker login.
inst 'n\n' -- --step registry
check "registry: public is remembered" all '[ "$code" = 0 ]' 'grep -qx "STEP_registry=done" "$srv/.env.install"'
rm -f "$srv/.env.install"
inst 'y\n' STUB_GROUPS=docker -- --step registry
check "registry: private runs docker login" logged "docker login ghcr.io"

# 6. DNS: right address, wrong address.
inst '' STUB_DNS=203.0.113.7 -- --step dns --domain staging.example.com --edge none
check "dns: points here" all '[ "$code" = 0 ]' 'said "points at this server"'
rm -f "$srv/.env.install"
inst 'n\n' STUB_DNS=198.51.100.9 -- --step dns --domain staging.example.com --edge none
check "dns: other address asks, no stops" all '[ "$code" = 0 ]' 'said "points at 198.51.100.9"' 'said "stopped at step"' '[ ! -f "$srv/.env.install" ]'
inst '' -- --step dns --domain "bad domain"
check "dns: refuses a bad domain" [ "$code" = 1 ]

# 6b. The Cloudflare proxy (IO-245): asked once, remembered, and the DNS step
# does not compare the address, because the name resolves to Cloudflare.
rm -f "$srv/.env.install"
inst '' STUB_DNS=104.21.0.1 -- --step dns --domain cf.example.com --edge cloudflare
check "dns cloudflare: no address mismatch, done" all '[ "$code" = 0 ]' 'said "behind the Cloudflare proxy that is a Cloudflare address"' \
  '! said "points at"' '! said "stopped at step"' 'grep -qx "STEP_dns=done" "$srv/.env.install"'
rm -f "$srv/.env.install"
inst 'y\n' STUB_DNS=104.21.0.1 -- --step dns --domain cf.example.com
check "dns asks about the proxy and remembers yes" all '[ "$code" = 0 ]' 'said "Is the site behind the Cloudflare proxy"' \
  'grep -qx "EDGE_PROXY=cloudflare" "$srv/.env.install"' '! said "points at"'
rm -f "$srv/.env.install"
inst 'n\nn\n' STUB_DNS=198.51.100.9 -- --step dns --domain cf.example.com
check "dns asks about the proxy and remembers no, then compares as before" all 'grep -qx "EDGE_PROXY=none" "$srv/.env.install"' \
  'said "points at 198.51.100.9"'
rm -f "$srv/.env.install"
inst '' STUB_DNS= -- --step dns --domain cf.example.com --edge cloudflare
check "dns cloudflare: unresolved asks for a proxied record" all '[ "$code" = 0 ]' 'said "orange cloud (Proxied)"' 'said "stopped at step"'
inst '' -- --step dns --domain cf.example.com --edge proxied
check "--edge refuses another value" all '[ "$code" = 1 ]' 'said "none or cloudflare"'
inst '' -- --edge
check "--edge needs a value" [ "$code" = 1 ]
rm -f "$srv/.env.install"

# 7. The env file, backups off (staging) and on.
# shellcheck disable=SC2086
inst '' $init_vars -- --step env --domain staging.example.com --backup off
check "env off: written and checked" all '[ "$code" = 0 ]' 'bash "$srv/deploy/init-env.sh" --check "$envf" >/dev/null'
check "env off: BACKUP_ENABLED=false, values empty, keys kept" all 'grep -qx "BACKUP_ENABLED=false" "$envf"' \
  'grep -qx "BACKUP_S3_BUCKET=" "$envf"' 'grep -qx "BACKUP_LOCK_S3_BUCKET=" "$envf"' '! grep -q "^[A-Z].*=.*CHANGEME" "$envf"'
check "env off: site address" grep -qx "SITE_ADDRESS=staging.example.com" "$envf"
check "env off: mode 600" [ "$(stat -c %a "$envf")" = 600 ]
inst '' -- --list
check "list: env, mail and google done from the file" all 'said "✓  7. env"' 'said "✓  5. mail"' 'said "✓  6. google"'
rm -f "$envf"
# shellcheck disable=SC2086
inst '' $init_vars INIT_BACKUP_S3_ENDPOINT=https://s3.example.net INIT_BACKUP_S3_REGION=eu \
  INIT_BACKUP_S3_BUCKET=b INIT_BACKUP_LOCK_S3_BUCKET=l INIT_BACKUP_S3_KEY=k INIT_BACKUP_S3_SECRET=s \
  -- --step env --domain cre.example.com --backup on
check "env on: written and checked" all '[ "$code" = 0 ]' 'grep -qx "BACKUP_ENABLED=true" "$envf"' 'grep -qx "BACKUP_LOCK_S3_BUCKET=l" "$envf"'
# A file with a value left: the step lists it and stops on no.
sed -i 's/^SMTP_PASSWORD=.*/SMTP_PASSWORD=CHANGEME/' "$envf"
inst 'n\n' -- --step env
check "env incomplete: names the key, stops" all '[ "$code" = 0 ]' 'said "SMTP_PASSWORD is still CHANGEME"' 'said "stopped at step"'

# 7b. The env file behind Cloudflare: EDGE_PROXY=cloudflare, the dashboard and
# file steps are shown, and the step waits until the Origin CA files are there.
rm -f "$envf" "$srv/.env.install"
# shellcheck disable=SC2086
inst 'n\n' $init_vars -- --step env --domain cf.example.com --backup off --edge cloudflare
check "env cloudflare: EDGE_PROXY written" all 'grep -qx "EDGE_PROXY=cloudflare" "$envf"' '[ "$(grep -c "^EDGE_PROXY=" "$envf")" = 1 ]'
check "env cloudflare: shows the dashboard and file steps" all 'said "Full (strict)"' 'said "Authenticated Origin Pulls"' \
  'said "Origin Server > Create Certificate"' 'said "$srv/.cloudflare/origin.key"' 'said "chmod 600"'
check "env cloudflare: stops while the files are missing" all '[ "$code" = 0 ]' 'said "origin.pem is missing"' 'said "stopped at step"'
inst '' -- --list
check "list: env not done without the files" said "·  7. env"
mkdir -p "$srv/.cloudflare"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=cf.example.com \
  -addext "subjectAltName=DNS:cf.example.com" -keyout "$srv/.cloudflare/origin.key" \
  -out "$srv/.cloudflare/origin.pem" >/dev/null 2>&1
chmod 600 "$srv/.cloudflare/origin.key"
inst '' -- --step env
check "env cloudflare: passes once the files are there, no question" all '[ "$code" = 0 ]' '! said "Is the site behind"' \
  '! said "stopped at step"' 'said "ok"'
inst '' -- --list
check "list: env done with the files" said "✓  7. env"
# A site without the setting is none, and is not asked.
sed -i '/^EDGE_PROXY=/d' "$envf"
rm -f "$srv/.env.install"
inst '' -- --step dns --domain cf.example.com
check "an env file without EDGE_PROXY means none" all '! said "Is the site behind"' 'said "does not resolve"'
rm -f "$envf" "$srv/.env.install"

# 8. Steps only a human confirms are remembered.
inst 'y\n' -- --step secrets
check "secrets: yes is remembered" grep -qx "STEP_secrets=done" "$srv/.env.install"
inst 'n\n' -- --step checklist
check "checklist: no is not remembered" all '[ "$code" = 0 ]' '! grep -q "STEP_checklist" "$srv/.env.install"'

# 9. Logs: the journald drop-in through sudo.
inst 'y\n' -- --step logs
check "logs: runs logs/setup.sh as root" all '[ "$code" = 0 ]' 'logged "^sudo sh .*logs/setup.sh journald --retention-days 90 --max-size 2G"' '[ -f "$work/journald/60-cre.conf" ]'

# 10. --yes without a terminal: docker login still needs a human.
rm -f "$srv/.env.install"
out=$(cd "$srv" && env -i PATH="$P" HOME="$work/home" CALLS="$work/calls.log" WORK="$work" \
  STUB_GROUPS=docker sh deploy/install.sh --yes --step registry </dev/null 2>&1)
code=$?
check "--yes: docker login is left to the admin" all '[ "$code" = 0 ]' 'said "docker login needs you"'

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
