#!/bin/sh
# The steps are called by name (do_$step, done_$step, manual_$step):
# shellcheck disable=SC2329
# Set up a new server, step by step (IO-245). It walks the admin through the
# runbook's "Set up a new server" and runs the scripts that already exist:
# check-docker.sh, init-env.sh, logs/setup.sh, upgrade.sh and grant-admin.sh.
# Run it on the server, from the repository clone; `--help` lists the options.
#
# Every step first looks whether it is already done and then skips it, so the
# walkthrough can stop (for a new login after joining the docker group, for a
# DNS change, for a value still to get) and run again. Steps that only a human
# can confirm (Brevo, Google, the secret store, the first admin, the
# checklist) are remembered in .env.install at the repository root.
#
# Nothing runs as root without asking first. --manual prints every step and
# its commands and runs nothing; --step NAME runs one step.
#
# The whole script runs inside main(): the first deploy checks out a tag,
# which may replace this file while it runs.
set -eu
umask 077

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
env_file=${ENV_FILE:-$root/.env.prod}
case "$env_file" in /*) ;; *) env_file=$(pwd)/$env_file ;; esac
state_file=${INSTALL_STATE:-$root/.env.install}
digest_log=${DIGEST_FILE:-$root/.env.digests}.log
journald_conf=${CRE_JOURNALD_CONF:-/etc/systemd/journald.conf.d/60-cre.conf}
docker_script_url=https://get.docker.com
runbook=docs/runbooks/deploy.md
reference=docs/runbooks/deploy-reference.md
steps="docker clock registry dns mail google env secrets logs deploy admin checklist"

# ---------------------------------------------------------------- output

# Colour and marks only on a terminal (https://no-color.org).
setup_ui() {
  if [ "${1:-}" != off ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ] && [ -t 1 ]; then
    e=$(printf '\033')
    B="${e}[1m" D="${e}[2m" R="${e}[31m" G="${e}[32m" Y="${e}[33m" C="${e}[36m" N="${e}[0m"
    fancy=1
  else
    B='' D='' R='' G='' Y='' C='' N='' fancy=0
  fi
}
setup_ui

say() { if [ "$fancy" = 1 ]; then printf '  %s•%s %s\n' "$D" "$N" "$*"; else printf 'install: %s\n' "$*"; fi; }
ok() { if [ "$fancy" = 1 ]; then printf '  %s✓%s %s\n' "$G" "$N" "$*"; else printf 'install: %s\n' "$*"; fi; }
warn() { if [ "$fancy" = 1 ]; then printf '  %s!%s %s\n' "$Y" "$N" "$*"; else printf 'install: %s\n' "$*"; fi; }
bad() { if [ "$fancy" = 1 ]; then printf '  %s✗ %s%s\n' "$R" "$*" "$N" >&2; else printf 'install: %s\n' "$*" >&2; fi; }
die() {
  bad "$*"
  exit 1
}
# cmd <command...>: show a command the admin can run (or that is run next).
cmd() { printf '      %s$ %s%s\n' "$C" "$*" "$N"; }
# text <line...>: plain explanation, indented.
text() { for l in "$@"; do printf '    %s\n' "$l"; done; }

usage() {
  cat <<EOF
${B}deploy/install.sh${N} sets up a new server, step by step.

${B}Usage${N}
  deploy/install.sh                 walk through every step, asking first
  deploy/install.sh --manual        print every step and its commands; run nothing
  deploy/install.sh --list          show the steps and which are done
  deploy/install.sh --step ${C}NAME${N}     run one step (names below)

${B}Options${N}
  --domain D          the site's host name, e.g. staging.example.com
  --backup on|off     backups on (production) or off (staging may skip them)
  --edge MODE         none (the default) or cloudflare: is the site behind the
                      Cloudflare proxy (orange cloud)? Asked when not given
  --version V         the release to deploy first, e.g. v1.0.0
  --yes               answer yes to every question (no root step is skipped);
                      steps that need a human (docker login, prompts) still ask
  --no-color          plain output (also NO_COLOR=1)
  -h, --help          this help

${B}Steps${N}
$(for s in $steps; do printf '  %-10s %s\n' "$s" "$(title_of "$s")"; done)

Exit codes: 0 done (or stopped on purpose, with what to do next), 1 failed.
The runbook ($runbook, "Set up a new server") explains every step.
EOF
}

# ------------------------------------------------------------- questions

# can_ask: a human can answer (a terminal, or the tests' piped answers).
can_ask() { [ -t 0 ] || [ "${INSTALL_FORCE_PROMPT:-}" = 1 ]; }

# ask <question> [default y|n]: 0 for yes. --yes says yes. Without a
# terminal the answer is no, so nothing runs that nobody agreed to.
ask() {
  def=${2:-n}
  if [ "$assume_yes" = 1 ]; then return 0; fi
  if [ "$def" = y ]; then hint='[Y/n]'; else hint='[y/N]'; fi
  can_ask || return 1
  printf '\n  %s?%s %s %s%s%s ' "$C" "$N" "$1" "$D" "$hint" "$N"
  read -r a || a=
  case "$a" in
    '') [ "$def" = y ] ;;
    y | Y | yes | YES | Yes) return 0 ;;
    *) return 1 ;;
  esac
}

# input <prompt> [default]: sets REPLY.
input() {
  REPLY=
  if can_ask; then
    printf '\n  %s?%s %s%s: ' "$C" "$N" "$1" "${2:+ ${D}[$2]${N}}"
    read -r REPLY || REPLY=
  fi
  [ -n "$REPLY" ] || REPLY=${2:-}
}

# ------------------------------------------------------------------ state

env_get() {
  [ -f "$2" ] || return 0
  sed -n "s/^$1=//p" "$2" | tail -1 | tr -d '\r'
}

marked() { [ "$(env_get "STEP_$1" "$state_file")" = "done" ]; }
# remember <KEY=value>: one line in the state file (the last one of a key wins).
remember() {
  if [ ! -f "$state_file" ]; then
    echo "# Written by deploy/install.sh: steps a human confirmed. Safe to delete." >"$state_file"
  fi
  echo "$1" >>"$state_file"
}
mark() { remember "STEP_$1=done"; }

as_root() {
  if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi
}

in_docker_group() {
  [ "$(id -u)" = 0 ] || id -nG 2>/dev/null | tr ' ' '\n' | grep -qx docker
}

# The domain: --domain, else the env file, else a question.
need_domain() {
  [ -n "$domain" ] || domain=$(env_get SITE_ADDRESS "$env_file")
  if [ -z "$domain" ]; then
    input "Domain of this server (e.g. staging.example.com)"
    domain=$REPLY
  fi
  case "$domain" in
    '') return 1 ;;
    *[!A-Za-z0-9.-]*) die "the domain must be a bare host name such as example.com" ;;
  esac
}

# The proxy mode (IO-245): --edge, else the env file (EDGE_PROXY, none when the
# key is missing), else what was answered before, else a question. Sets $edge
# to none or cloudflare.
need_edge() {
  if [ -z "$edge" ] && [ -f "$env_file" ]; then
    edge=$(env_get EDGE_PROXY "$env_file" | tr '[:upper:]' '[:lower:]')
    [ -n "$edge" ] || edge=none
  fi
  [ -n "$edge" ] || edge=$(env_get EDGE_PROXY "$state_file")
  if [ -z "$edge" ]; then
    text "With the Cloudflare proxy (orange cloud) visitors reach Cloudflare, not this server." \
      "Caddy then uses a Cloudflare Origin CA certificate instead of Let's Encrypt."
    if ask "Is the site behind the Cloudflare proxy (orange cloud)?"; then edge=cloudflare; else edge=none; fi
    remember "EDGE_PROXY=$edge"
  fi
  case "$edge" in
    none | cloudflare) ;;
    *) die "EDGE_PROXY is '$edge' in $env_file; use none or cloudflare" ;;
  esac
}

# The folder with origin.pem and origin.key (compose.cloudflare.yaml).
origin_dir() {
  d=$(env_get CLOUDFLARE_ORIGIN_DIR "$env_file")
  [ -n "$d" ] || d=$root/.cloudflare
  case "$d" in /*) ;; *) d=$root/deploy/compose/$d ;; esac
  printf '%s' "$d"
}

filled() { # filled <KEY>: set in the env file and not CHANGEME
  v=$(env_get "$1" "$env_file")
  [ -n "$v" ] && case "$v" in *CHANGEME*) false ;; *) true ;; esac
}

# ------------------------------------------------------------- the steps

title_of() {
  case "$1" in
    docker) echo "Docker Engine and the docker group" ;;
    clock) echo "Keep the clock in sync" ;;
    registry) echo "Log in to the image registry (private images only)" ;;
    dns) echo "Point the domain at this server" ;;
    mail) echo "Brevo for OTP e-mail" ;;
    google) echo "Google sign-in" ;;
    env) echo "Write .env.prod (and choose backups on or off)" ;;
    secrets) echo "Copy the secrets to the team secret store" ;;
    logs) echo "Keep the container logs on disk" ;;
    deploy) echo "First deploy" ;;
    admin) echo "Make the first admin" ;;
    checklist) echo "Staging acceptance checklist" ;;
  esac
}

# done_<step>: 0 when the step needs nothing more.
done_docker() {
  command -v docker >/dev/null 2>&1 && in_docker_group &&
    docker version --format '{{.Server.Version}}' >/dev/null 2>&1 &&
    sh "$here/check-docker.sh" >/dev/null 2>&1
}
done_clock() {
  command -v timedatectl >/dev/null 2>&1 &&
    [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]
}
done_registry() { marked registry || grep -q '"ghcr.io"' "${DOCKER_CONFIG:-$HOME/.docker}/config.json" 2>/dev/null; }
done_dns() { marked dns; }
done_mail() { marked mail || { filled SMTP_USER && filled SMTP_PASSWORD; }; }
done_google() { marked google || { filled GOOGLE_CLIENT_ID && filled GOOGLE_CLIENT_SECRET; }; }
done_env() { [ -f "$env_file" ] && bash "$here/init-env.sh" --check "$env_file" >/dev/null 2>&1; }
done_secrets() { marked secrets; }
done_logs() { [ -f "$journald_conf" ]; }
done_deploy() { [ -s "$digest_log" ]; }
done_admin() { marked admin; }
done_checklist() { marked checklist; }

# manual_<step>: what to do by hand (the --manual text).
manual_docker() {
  text "Docker Engine 28+ with Compose 2.32+, and the deploy user in the docker group."
  text "Install with Docker's convenience script (review it first), or follow docs.docker.com:"
  cmd "curl -fsSL $docker_script_url -o get-docker.sh && less get-docker.sh"
  cmd "sudo sh get-docker.sh"
  cmd "sudo usermod -aG docker \$USER    # then log out and back in"
  cmd "sh deploy/check-docker.sh"
  text "The docker group is root on this host: add only the deploy user."
}
manual_clock() {
  text "Sessions, codes, Google checks, backups and the audit log use the host clock."
  cmd "sudo timedatectl set-ntp true"
  text "Check: timedatectl shows 'System clock synchronized: yes'."
}
manual_registry() {
  text "Skip it if the packages are public. Use a read-only token."
  cmd "docker login ghcr.io"
}
manual_dns() {
  text "Without the Cloudflare proxy (EDGE_PROXY=none, the default): an A record for the"
  text "domain to this server's address, at any DNS provider (or Cloudflare with the grey"
  text "cloud); no AAAA record yet. Caddy gets a Let's Encrypt certificate by itself."
  cmd "dig +short ${domain:-<domain>}"
  text "Behind the Cloudflare proxy (EDGE_PROXY=cloudflare): the same A record, with the orange"
  text "cloud on. The domain then resolves to Cloudflare, not to this server; that is right."
  text "Details: $reference#dns-and-tls"
}
manual_mail() {
  text "Verify the sending domain at Brevo (SPF, DKIM, DMARC, brevo-code) and create an SMTP key."
  text "You need SMTP_USER and SMTP_PASSWORD for the env step. Details: $reference#brevo-otp-e-mail"
}
manual_google() {
  text "Create an OAuth client with https://${domain:-<domain>} as origin and"
  text "https://${domain:-<domain>}/api/v1/auth/google/callback as redirect URI."
  text "You need GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET. Details: $reference#google-sign-in"
}
manual_env() {
  text "init-env.sh makes the secrets and asks for the rest. Backups: production on,"
  text "staging may run with BACKUP_ENABLED=false (then leave the BACKUP_* values empty)."
  cmd "deploy/init-env.sh --domain ${domain:-<domain>}"
  cmd "deploy/init-env.sh --check"
  text "With backups on you need two off-site buckets: BACKUP_S3_BUCKET and an object-lock"
  text "BACKUP_LOCK_S3_BUCKET (docs/runbooks/restore.md)."
  text "Behind the Cloudflare proxy (orange cloud) add --edge-proxy cloudflare (it writes"
  text "EDGE_PROXY=cloudflare) and do the Cloudflare steps below; without the proxy skip them."
  manual_cloudflare
}
# What to do in the Cloudflare dashboard and on this server (EDGE_PROXY=cloudflare).
manual_cloudflare() {
  dir=$(origin_dir)
  text "Cloudflare dashboard, for this domain:"
  text "  1. SSL/TLS > Overview: set the encryption mode to Full (strict)."
  text "  2. SSL/TLS > Origin Server > Create Certificate: let Cloudflare make the key, list the"
  text "     domain and *.<domain>, 15 years. Copy the certificate and the private key (shown once)."
  text "  3. SSL/TLS > Origin Server > Authenticated Origin Pulls: turn it on."
  text "  4. DNS: the A record to this server with the orange cloud (Proxied)."
  text "On this server (mode 600, never in git; there is no Let's Encrypt in this mode):"
  cmd "mkdir -p $dir && chmod 700 $dir"
  cmd "cat > $dir/origin.pem      # paste the certificate, then Ctrl-D"
  cmd "cat > $dir/origin.key      # paste the private key, then Ctrl-D"
  cmd "chmod 600 $dir/origin.key"
  text "Details: $reference#dns-and-tls"
}
manual_secrets() {
  text "Copy every secret from .env.prod to the team secret store. Never paste .env.prod in chat."
  text "Keep BACKUP_CIPHER_PASS off the server's own backup bucket."
}
manual_logs() {
  cmd "sudo deploy/logs/setup.sh journald --retention-days 90 --max-size 2G"
}
manual_deploy() {
  text "Deploy a release (cut v1.0.0 first on a new site) or a full SHA on staging:"
  cmd "deploy/upgrade.sh --dry-run ${version:-v1.0.0}"
  cmd "deploy/upgrade.sh ${version:-v1.0.0}"
}
manual_admin() {
  text "Sign up on https://${domain:-<domain>}/register with the admin's e-mail, enter the code, then:"
  cmd "deploy/grant-admin.sh"
}
manual_checklist() {
  text "Go through $reference#staging-acceptance-checklist and tick every item."
}

# do_<step>: run the step. 0 done, 1 failed, 2 stopped for the admin
# (the walkthrough ends there, with what to do next).
do_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    warn "Docker is not installed."
    text "Docker's convenience script ($docker_script_url) installs Docker Engine and Compose" \
      "from Docker's own packages. It runs as root."
    if ! ask "Download it and show where it is, so you can read it?" y; then
      manual_docker
      return 2
    fi
    tmp=$(mktemp "${TMPDIR:-/tmp}/get-docker.XXXXXX")
    curl -fsSL "$docker_script_url" -o "$tmp" || {
      bad "could not download $docker_script_url"
      return 1
    }
    ok "downloaded to $tmp (read it with: less $tmp)"
    if ! ask "Run it now with sudo?"; then
      say "run it yourself, then run deploy/install.sh again:"
      cmd "sudo sh $tmp"
      return 2
    fi
    as_root sh "$tmp" || {
      bad "the Docker install script failed"
      return 1
    }
    rm -f "$tmp"
    ok "Docker installed"
  fi
  if ! in_docker_group; then
    user=$(id -un)
    warn "$user is not in the docker group, so docker needs sudo."
    text "Members of the docker group can control Docker, which is root on this host." \
      "Add only the deploy user."
    if ask "Add $user to the docker group?" y; then
      as_root usermod -aG docker "$user" || {
        bad "usermod failed"
        return 1
      }
      ok "added $user to the docker group"
      warn "the group counts only after a new login. Log out and back in, then:"
      cmd "deploy/install.sh"
      return 2
    fi
    manual_docker
    return 2
  fi
  if ! docker version --format '{{.Server.Version}}' >/dev/null 2>&1; then
    warn "the Docker daemon does not answer"
    if command -v systemctl >/dev/null 2>&1 && ask "Start it now (sudo systemctl enable --now docker)?" y; then
      as_root systemctl enable --now docker || return 1
    else
      return 2
    fi
  fi
  sh "$here/check-docker.sh" || {
    bad "this Docker is too old; upgrade Docker Engine and Compose, then run deploy/install.sh again"
    return 1
  }
}

do_clock() {
  if ! command -v timedatectl >/dev/null 2>&1; then
    warn "no timedatectl here; keep the clock in sync with your system's NTP client"
    return 0
  fi
  if ask "Turn on NTP time sync (sudo timedatectl set-ntp true)?" y; then
    as_root timedatectl set-ntp true || return 1
    ok "NTP is on; timedatectl may take a minute to show the clock as synchronized"
    return 0
  fi
  manual_clock
}

do_registry() {
  if ! ask "Are the images private (does this server need docker login ghcr.io)?"; then
    say "public images: nothing to do"
    mark registry
    return 0
  fi
  if ! can_ask; then
    warn "docker login needs you; run it, then run deploy/install.sh again:"
    cmd "docker login ghcr.io"
    return 2
  fi
  text "Use a read-only token (GitHub: a classic token with read:packages)."
  docker login ghcr.io || return 1
}

do_dns() {
  need_domain || {
    warn "no domain given"
    return 2
  }
  need_edge
  addr=$(getent ahostsv4 "$domain" 2>/dev/null | awk 'NR == 1 { print $1 }') || addr=
  mine=$(hostname -I 2>/dev/null || true)
  if [ -z "$addr" ]; then
    if [ "$edge" = cloudflare ]; then
      warn "$domain does not resolve yet. Add an A record to this server with the orange cloud (Proxied), wait, then run again."
    else
      warn "$domain does not resolve yet. Add an A record to this server, wait, then run again."
    fi
    return 2
  fi
  if [ "$edge" = cloudflare ]; then
    # With the orange cloud the name resolves to Cloudflare, so a mismatch with
    # this host's address is expected and says nothing about the setup.
    ok "$domain resolves ($addr); behind the Cloudflare proxy that is a Cloudflare address, not this server"
    text "The A record in Cloudflare must point to this server's public address, with the orange cloud."
    mark dns
    return 0
  fi
  case " $mine " in
    *" $addr "*) ok "$domain points at this server ($addr)" ;;
    *)
      warn "$domain points at $addr; this host has: ${mine:-unknown}"
      text "Behind NAT or a load balancer this can be right. Otherwise fix the A record."
      ask "Is $addr the right public address?" || return 2
      ;;
  esac
  if command -v dig >/dev/null 2>&1 && [ -n "$(dig +short AAAA "$domain" 2>/dev/null)" ]; then
    warn "$domain has an AAAA record. Remove it until you enable IPv6 ($runbook#enable-ipv6-optional)."
  fi
  mark dns
}

# confirm_step <step>: a step only a human can do.
confirm_step() {
  "manual_$1"
  if ask "Done?"; then
    mark "$1"
    return 0
  fi
  warn "come back to it: deploy/install.sh --step $1"
  return 0
}
do_mail() { need_domain || true; confirm_step mail; }
do_google() { need_domain || true; confirm_step google; }
do_secrets() { confirm_step secrets; }
do_checklist() { confirm_step checklist; }

do_env() {
  if [ ! -f "$env_file" ]; then
    need_domain || {
      warn "the env file needs the domain"
      return 2
    }
    need_edge
    if [ -z "$backup" ]; then
      text "Backups copy the database off-site every day (pgBackRest)." \
        "Production needs them. Staging may run without them."
      if ask "Turn backups on?" y; then backup=on; else backup=off; fi
    fi
    example=$root/deploy/compose/env.prod.example
    if [ "$backup" = off ]; then
      # Same keys, so upgrade.sh still finds them; empty values are not asked.
      example=$(mktemp)
      sed -e 's/^BACKUP_ENABLED=.*/BACKUP_ENABLED=false/' \
        -e '/^BACKUP_[A-Z0-9_]*=CHANGEME$/s/=CHANGEME$/=/' \
        "$root/deploy/compose/env.prod.example" >"$example"
      say "backups off: BACKUP_ENABLED=false, the BACKUP_* values stay empty"
    else
      text "Backups on: have the off-site endpoint, region, keys and two buckets ready" \
        "(BACKUP_S3_BUCKET and the object-lock BACKUP_LOCK_S3_BUCKET; docs/runbooks/restore.md)." \
        "Empty answers stay CHANGEME; fill them in .env.prod later."
    fi
    text "init-env.sh asks for each value it cannot make. Secrets are hidden and never printed."
    bash "$here/init-env.sh" --domain "$domain" --edge-proxy "$edge" --example "$example" --output "$env_file" || {
      [ "$backup" != off ] || rm -f "$example"
      return 1
    }
    [ "$backup" != off ] || rm -f "$example"
  fi
  need_edge
  if [ "$edge" = cloudflare ] && { [ ! -f "$(origin_dir)/origin.pem" ] || [ ! -f "$(origin_dir)/origin.key" ]; }; then
    text "The site is behind the Cloudflare proxy. Caddy needs the Origin CA certificate and key" \
      "as files, and Cloudflare must be set up for it:"
    manual_cloudflare
  fi
  while ! bash "$here/init-env.sh" --check "$env_file"; do
    warn "fix the problems above: the values in $env_file (an editor, mode stays 600) or the Origin CA files"
    ask "Check again?" y || return 2
  done
}

do_logs() {
  text "Container logs go to the host journal; keep them 90 days, at most 2 GB."
  if ask "Write the journald drop-in now (sudo)?" y; then
    as_root sh "$here/logs/setup.sh" journald --retention-days 90 --max-size 2G || return 1
    return 0
  fi
  manual_logs
  return 2
}

do_deploy() {
  done_env || {
    warn "the env file is not ready; run: deploy/install.sh --step env"
    return 2
  }
  git -C "$root" fetch --quiet --tags 2>/dev/null || warn "git fetch --tags failed; using the tags already here"
  latest=$(git -C "$root" tag --list 'v[0-9]*' --sort=-v:refname | head -1)
  if [ -z "$version" ]; then
    if [ -n "$latest" ]; then
      say "newest release tags: $(git -C "$root" tag --list 'v[0-9]*' --sort=-v:refname | head -5 | tr '\n' ' ')"
    else
      warn "no release tags yet: cut v1.0.0 ($runbook#cut-a-release) or give a full SHA"
    fi
    input "Version to deploy" "$latest"
    version=$REPLY
  fi
  [ -n "$version" ] || return 2
  sh "$here/upgrade.sh" --dry-run "$version" || return 1
  ask "Deploy $version now?" y || return 2
  sh "$here/upgrade.sh" "$version"
}

do_admin() {
  need_domain || true
  manual_admin
  if ! ask "Has the admin signed up and entered the code?"; then
    warn "come back to it: deploy/install.sh --step admin"
    return 0
  fi
  sh "$here/grant-admin.sh" || return 1
  mark admin
}

# ------------------------------------------------------------------- main

state_mark() { # state_mark <step>: the list marker for a step
  if "done_$1" 2>/dev/null; then printf '%s✓%s' "$G" "$N"; else printf '%s·%s' "$D" "$N"; fi
}

list_steps() {
  printf '\n  %sSetup steps%s  %s(✓ done)%s\n' "$B" "$N" "$D" "$N"
  i=0
  for s in $steps; do
    i=$((i + 1))
    printf '  %s %2d. %-10s %s\n' "$(state_mark "$s")" "$i" "$s" "$(title_of "$s")"
  done
}

manual() {
  printf '%sSet up a new server by hand%s (the same steps as %s)\n' "$B" "$N" "$runbook"
  i=0
  for s in $steps; do
    i=$((i + 1))
    printf '\n%s%s%2d. %s%s\n' "$B" "$C" "$i" "$(title_of "$s")" "$N"
    "manual_$s"
  done
  printf '\nRun the walkthrough instead: deploy/install.sh\n'
}

run_step() {
  s=$1 i=$2 n=$3
  if [ "$fancy" = 1 ]; then
    printf '\n%s%s▸ Step %d/%d · %s%s\n' "$B" "$C" "$i" "$n" "$(title_of "$s")" "$N"
  else
    printf '\n==> Step %d/%d: %s\n' "$i" "$n" "$(title_of "$s")"
  fi
  if [ "$only" != "$s" ] && "done_$s" 2>/dev/null; then
    ok "already done"
    return 0
  fi
  rc=0
  "do_$s" || rc=$?
  case "$rc" in
    0) if "done_$s" 2>/dev/null; then ok "done"; fi ;;
    2)
      printf '\n'
      warn "stopped at step $i ($s). Run deploy/install.sh again to go on; done steps are skipped."
      exit 0
      ;;
    *)
      bad "step $i ($s) failed. Fix it, then: deploy/install.sh --step $s"
      exit 1
      ;;
  esac
}

main() {
  domain='' backup='' edge='' version='' assume_yes=0 only='' mode=walk
  while [ $# -gt 0 ]; do
    case "$1" in
      --manual) mode=manual ;;
      --list) mode=list ;;
      --step)
        [ $# -gt 1 ] || die "--step needs a name: $steps"
        only=$2
        shift
        ;;
      --domain)
        [ $# -gt 1 ] || die "--domain needs a host name"
        domain=$2
        shift
        ;;
      --backup)
        [ $# -gt 1 ] || die "--backup needs on or off"
        case "$2" in on | off) backup=$2 ;; *) die "--backup is on or off" ;; esac
        shift
        ;;
      --edge)
        [ $# -gt 1 ] || die "--edge needs none or cloudflare"
        case "$2" in none | cloudflare) edge=$2 ;; *) die "--edge is none or cloudflare" ;; esac
        shift
        ;;
      --version)
        [ $# -gt 1 ] || die "--version needs a release"
        version=$2
        shift
        ;;
      --yes) assume_yes=1 ;;
      --no-color) setup_ui off ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "unknown argument $1 (see deploy/install.sh --help)" ;;
    esac
    shift
  done
  if [ -n "$only" ]; then
    case " $steps " in *" $only "*) ;; *) die "no step '$only'; steps: $steps" ;; esac
  fi
  [ "$(uname -s)" = Linux ] || [ "$mode" != walk ] || die "run it on the Linux server"
  [ -d "$root/.git" ] || [ "$mode" != walk ] || die "run it from a git clone of the repository"

  case "$mode" in
    manual)
      manual
      return 0
      ;;
    list)
      list_steps
      return 0
      ;;
  esac

  # shellcheck disable=SC2086 # count the words
  n=$(printf '%s\n' $steps | wc -l)
  if [ -n "$only" ]; then
    i=0
    for s in $steps; do
      i=$((i + 1))
      [ "$s" != "$only" ] || run_step "$s" "$i" "$n"
    done
    return 0
  fi

  printf '\n  %s%sCRE server setup%s\n' "$B" "$C" "$N"
  text "This walks through $runbook, \"Set up a new server\"." \
    "It asks before each change and before anything runs as root." \
    "Stop any time (Ctrl-C); run it again to go on."
  list_steps
  if ! can_ask && [ "$assume_yes" != 1 ]; then
    warn "no terminal to ask on: run it in a terminal, add --yes, or print the steps with --manual"
    return 0
  fi
  ask "Start?" y || return 0
  i=0
  for s in $steps; do
    i=$((i + 1))
    run_step "$s" "$i" "$n"
  done
  printf '\n'
  ok "${B}the server is set up${N}"
  say "upgrades from now on: deploy/upgrade.sh"
}

main "$@"
exit $?
