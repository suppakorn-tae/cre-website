#!/bin/sh
# all() takes command strings that it evaluates later:
# shellcheck disable=SC2016
# Tests for deploy/upgrade.sh and the .env.prod fallback in deploy.sh
# (IO-245). POSIX sh, no docker: fakes for docker and curl on PATH, and a git
# shim that logs each call and runs the real git on throw-away repositories.
#   sh deploy/test/upgrade_test.sh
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
line_of() { grep -n -- "$1" "$work/calls.log" | head -1 | cut -d: -f1; }

realgit=$(command -v git)
mkdir "$work/bin"
cat >"$work/bin/git" <<EOF
#!/bin/sh
echo "git \$*" >>"\$CALLS"
"$realgit" "\$@"
rc=\$?
# The SSH session drops right after the checkout of the new tag.
case " \$* " in
  *" checkout --quiet \${STUB_HUP_ON_CHECKOUT:-@none@} "*) kill -HUP "\$PPID" ;;
esac
exit \$rc
EOF
cat >"$work/bin/curl" <<'EOF'
#!/bin/sh
echo "curl $*" >>"$CALLS"
[ -z "${STUB_CURL_FAIL:-}" ] || exit 22
EOF
cat >"$work/bin/docker" <<'EOF'
#!/bin/sh
dig() { printf 'sha256:%s' "$(printf '%s' "$1" | sha256sum | cut -c1-64)"; }
case "$1" in
  version) echo 29.0.0 ;;
  buildx)
    [ "$2" = version ] && exit 0
    for ref in "$@"; do :; done
    case "$ref" in *"${STUB_MISSING:-@none@}"*) exit 1 ;; esac
    printf '"%s"\n' "$(dig "$ref")"
    ;;
  compose)
    shift
    if [ "$1" = version ]; then echo 2.40.0; exit 0; fi
    all="$*"
    while [ "$1" = -f ]; do shift 2; done
    echo "compose $1 | $all" >>"$CALLS"
    if [ "$1" = pull ] && [ -n "${STUB_TERM_ON_PULL:-}" ]; then
      # The operator's session drops while the images download.
      kill -TERM "$PPID"
      exit 1
    fi
    [ "$1" != pull ] || [ -z "${STUB_PULL_FAIL:-}" ] || exit 1
    if [ "$1" = ps ]; then
      for s in keys s3-init migrate; do
        c=0
        [ "$s" != migrate ] || c=${STUB_MIGRATE_EXIT:-0}
        echo "svc|$s|exited||$c"
      done
      for s in db valkey rustfs gotenberg api worker web caddy backup; do
        h=healthy
        [ "$s" != "${STUB_UNHEALTHY:-}" ] || h=unhealthy
        echo "svc|$s|running|$h|0"
      done
    fi
    ;;
esac
EOF
chmod +x "$work/bin/git" "$work/bin/curl" "$work/bin/docker"

G() { "$realgit" -C "$work/src" -c user.name=t -c user.email=t@example.com "$@" >/dev/null; }

# A source repository with the deploy files of this checkout and four tags.
mkdir -p "$work/src"
"$realgit" init -q "$work/src"
cp -R "$repo/deploy" "$work/src/deploy"
cp "$repo/.gitignore" "$work/src/.gitignore"
G add -A && G commit -qm base && G tag v0.1.1
ex=$work/src/deploy/compose/env.prod.example
# v0.1.2: a new optional setting, and SMTP_FROM is no longer in the example.
grep -v '^SMTP_FROM=' "$ex" >"$ex.new" && mv "$ex.new" "$ex"
printf '\n# How long the new thing waits.\n# NEW_OPTIONAL=5s\n' >>"$ex"
G commit -qam "v0.1.2" && G tag v0.1.2
# v0.2.0: two new required settings and a migration.
printf '\n# A new required setting.\nNEW_REQUIRED=CHANGEME\n# A new generated secret.\nNEW_SECRET=CHANGEME-openssl-rand-hex-16\n' >>"$ex"
mkdir -p "$work/src/backend/migrations"
echo "SELECT 1;" >"$work/src/backend/migrations/20261130000000_new.up.sql"
G add -A && G commit -qm "v0.2.0" && G tag v0.2.0
# v0.1.3: a hotfix cut from v0.1.2, so not an ancestor of v0.2.0; it lacks
# the v0.2.0 migration.
G checkout -q -b hotfix v0.1.2 && echo "# fix" >>"$work/src/deploy/compose/init/gotenberg-start.sh"
G commit -qam "v0.1.3" && G tag v0.1.3
"$realgit" clone -q --bare "$work/src" "$work/origin.git"
"$realgit" clone -q "$work/origin.git" "$work/srv"
srv=$work/srv
"$realgit" -C "$srv" checkout -q v0.1.1
commit_of() { "$realgit" -C "$srv" rev-parse "$1^{commit}"; }
cur_head() { "$realgit" -C "$srv" rev-parse HEAD; }

envf=$srv/.env.prod
env INIT_IMAGE_REGISTRY=ghcr.io/acme/cre INIT_IMAGE_TAG=v0.1.1 \
  INIT_ACME_EMAIL=ops@example.com INIT_GOOGLE_CLIENT_ID=id.apps.googleusercontent.com \
  INIT_GOOGLE_CLIENT_SECRET=gs INIT_SMTP_USER=u INIT_SMTP_PASSWORD=p \
  INIT_BACKUP_S3_ENDPOINT=https://s3.example.net INIT_BACKUP_S3_REGION=eu \
  INIT_BACKUP_S3_BUCKET=b INIT_BACKUP_LOCK_S3_BUCKET=l INIT_BACKUP_S3_KEY=k \
  INIT_BACKUP_S3_SECRET=s bash "$srv/deploy/init-env.sh" --non-interactive \
  --output "$envf" >/dev/null 2>&1 || {
  echo "FAIL could not generate .env.prod"
  exit 1
}

# up <extra env...> -- <upgrade.sh args...>: run as the operator would, with
# no ENV_FILE or COMPOSE_EXTRA exported.
up() {
  envs=
  while [ "$1" != -- ]; do
    envs="$envs $1"
    shift
  done
  shift
  : >"$work/calls.log"
  # shellcheck disable=SC2086
  out=$(cd "$srv" && env -i PATH="$work/bin:$PATH" HOME="$work" CALLS="$work/calls.log" \
    UPGRADE_POLL=0 $envs sh deploy/upgrade.sh "$@" 2>&1)
  code=$?
}
sum() { cksum <"$envf"; }
# ds <args...>: deploy.sh as the operator runs it, with no exports.
ds() {
  : >"$work/calls.log"
  out=$(cd "$srv" && env -i PATH="$work/bin:$PATH" HOME="$work" CALLS="$work/calls.log" \
    sh deploy/backup/deploy.sh "$@" 2>&1)
  code=$?
}

# 1. A dirty checkout is refused, with the way out.
echo "# hand edit" >>"$srv/deploy/compose/init/gotenberg-start.sh"
up -- v0.1.2
check "dirty: exit 1" [ "$code" = 1 ]
check "dirty: names the file" said "gotenberg-start.sh"
check "dirty: says how to stash" said "git stash push"
check "dirty: says how to reset" said "git checkout -- <file>"
check "dirty: no fetch" [ -z "$(grep 'fetch' "$work/calls.log")" ]
"$realgit" -C "$srv" checkout -q -- deploy/compose/init/gotenberg-start.sh

# 2. An unknown version.
before=$(sum)
up -- v9.9.9
check "unknown tag: exit 1" [ "$code" = 1 ]
check "unknown tag: message" said "unknown version v9.9.9"
check "unknown tag: lists tags" said "v0.2.0"
check "unknown tag: env untouched" [ "$(sum)" = "$before" ]
up -- latest
check "latest refused" all '[ "$code" = 1 ]' 'said "not a release version"'

# 3. Images missing (release build not finished): stop before any change.
up STUB_MISSING=cre-worker -- v0.1.2
check "no images: exit 1" [ "$code" = 1 ]
check "no images: message" said "no images for v0.1.2"
check "no images: names the release run" said "release.yml"
check "no images: env untouched" [ "$(sum)" = "$before" ]
check "no images: checkout untouched" [ "$(cur_head)" = "$(commit_of v0.1.1)" ]

# 4. --dry-run prints the plan and changes nothing.
up -- --dry-run v0.1.2
check "dry run: exit 0" [ "$code" = 0 ]
check "dry run: plan" said "IMAGE_TAG v0.1.1 -> v0.1.2"
check "dry run: optional setting shown" said "NEW_OPTIONAL=5s"
check "dry run: optional comment shown" said "How long the new thing waits"
check "dry run: removed key reported" said "no longer used.*SMTP_FROM"
check "dry run: env untouched" [ "$(sum)" = "$before" ]
check "dry run: checkout untouched" [ "$(cur_head)" = "$(commit_of v0.1.1)" ]
check "dry run: no compose" [ -z "$(grep '^compose' "$work/calls.log")" ]
check "dry run: no backup" [ ! -e "$(find "$srv" -maxdepth 1 -name ".env.prod.bak.*" | head -1)" ]
check "dry run: no state" [ ! -f "$srv/.env.upgrade" ]

# 5. A full upgrade.
cp "$envf" "$work/orig.env"
up -- v0.1.2
check "upgrade: exit 0" [ "$code" = 0 ]
check "upgrade: IMAGE_TAG set" grep -qx "IMAGE_TAG=v0.1.2" "$envf"
n=$(wc -l <"$work/orig.env")
grep -v '^IMAGE_TAG=' "$work/orig.env" >"$work/orig.rest"
head -n "$n" "$envf" | grep -v '^IMAGE_TAG=' >"$work/new.rest"
check "upgrade: other lines untouched" cmp -s "$work/new.rest" "$work/orig.rest"
check "upgrade: removed key kept" grep -q "^SMTP_FROM=" "$envf"
check "upgrade: optional key appended commented" grep -qx "# NEW_OPTIONAL=5s" "$envf"
check "upgrade: optional header" grep -q "^# added by upgrade.sh v0.1.2 on " "$envf"
check "upgrade: optional not active" [ -z "$(grep '^NEW_OPTIONAL=' "$envf")" ]
check "upgrade: mode 600 kept" [ "$(stat -c %a "$envf")" = 600 ]
bak=$(find "$srv" -maxdepth 1 -name ".env.prod.bak.*" | head -1)
check "upgrade: backup copy" cmp -s "$bak" "$work/orig.env"
check "upgrade: backup mode 600" [ "$(stat -c %a "$bak")" = 600 ]
check "upgrade: checked out" [ "$(cur_head)" = "$(commit_of v0.1.2)" ]
check "upgrade: digests pinned" grep -q "^IMAGE_PIN_TAG=v0.1.2" "$srv/.env.digests"
check "upgrade: health url from PUBLIC_BASE_URL" logged "curl .*https://conriskexpert.com/api/v1/healthz"
check "upgrade: summary old" said "previous version: v0.1.1"
check "upgrade: summary new" said "now running:      v0.1.2"
check "upgrade: summary digests" said "IMAGE_DIGEST_API=sha256:"
check "upgrade: state" grep -qx "UPGRADE_PREVIOUS=v0.1.1" "$srv/.env.upgrade"
check "upgrade: compose uses the prod file" logged "compose pull | .*compose.prod.yaml"
f=$(line_of "git .*fetch --quiet --tags") c=$(line_of "git .*checkout --quiet") p=$(line_of "compose pull")
u=$(line_of "compose up") s=$(line_of "compose ps") h=$(line_of "^curl")
ordered() { # ordered <n...>: each number is set and smaller than the next
  prev=0
  for x in "$@"; do
    [ -n "$x" ] && [ "$x" -gt "$prev" ] || return 1
    prev=$x
  done
}
check "upgrade: order fetch, checkout, pull, up, ps, curl" ordered "$f" "$c" "$p" "$u" "$s" "$h"
oline() { printf '%s\n' "$out" | grep -n -- "$1" | head -1 | cut -d: -f1; }
check "upgrade: settings, check, pull, start, wait, health" ordered "$(oline '==> Settings')" \
  "$(oline '==> Check .env')" "$(oline '==> Pull')" "$(oline '==> Start')" "$(oline '==> Wait')" \
  "$(oline '==> Health')"

# 6. New required settings stop the upgrade before any change. A commented
# "# KEY=" in .env.prod does not count as set.
printf '# NEW_REQUIRED=old\n' >>"$envf"
before=$(sum)
rm -f "$srv"/.env.prod.bak.*
up -- v0.2.0
check "required: exit 2" [ "$code" = 2 ]
check "required: lists NEW_REQUIRED, commented in .env.prod" said "NEW_REQUIRED=CHANGEME"
check "required: shows its comment" said "A new required setting"
check "required: lists NEW_SECRET" said "NEW_SECRET="
check "required: offers --add-missing" said "upgrade.sh --add-missing v0.2.0"
check "required: env untouched" [ "$(sum)" = "$before" ]
check "required: checkout untouched" [ "$(cur_head)" = "$(commit_of v0.1.2)" ]
check "required: no pull" [ -z "$(grep '^compose pull' "$work/calls.log")" ]

# 7. --add-missing appends them and stops. .env.prod lacks a final newline:
# the appended block must not glue onto the last line.
printf '%s' "$(cat "$envf")" >"$envf"
cp -p "$envf" "$work/before7.env"
up -- --add-missing v0.2.0
check "add-missing: exit 2" [ "$code" = 2 ]
check "add-missing: appended placeholder" grep -qx "NEW_REQUIRED=CHANGEME" "$envf"
check "add-missing: generated secret" grep -Eqx "NEW_SECRET=[0-9a-f]{32}" "$envf"
check "add-missing: existing bytes untouched" sh -c "head -c $(wc -c <"$work/before7.env") '$envf' | cmp -s - '$work/before7.env'"
check "add-missing: last line not glued" grep -qx "# NEW_REQUIRED=old" "$envf"
check "add-missing: mode 600 kept" [ "$(stat -c %a "$envf")" = 600 ]
check "add-missing: backup kept" [ -n "$(ls "$srv"/.env.prod.bak.* 2>/dev/null)" ]
check "add-missing: no pull" [ -z "$(grep '^compose pull' "$work/calls.log")" ]
up -- v0.2.0
check "add-missing: CHANGEME still blocks at the check" all '[ "$code" = 1 ]' 'said "NEW_REQUIRED is still CHANGEME"'
check "add-missing: failed check puts the checkout back" [ "$(cur_head)" = "$(commit_of v0.1.2)" ]
check "add-missing: failed check puts IMAGE_TAG back" grep -qx "IMAGE_TAG=v0.1.2" "$envf"
sed -i 's/^NEW_REQUIRED=CHANGEME$/NEW_REQUIRED=filled/' "$envf"
before=$(sum)
up -- --add-missing v0.2.0
check "add-missing with nothing missing: stops, exit 0" all '[ "$code" = 0 ]' 'said "nothing required is missing"'
check "add-missing with nothing missing: no change" all '[ "$(sum)" = "$before" ]' '! logged "^compose pull"'

# 7b. A failed compose pull (after deploy.sh pinned the new tag) and a TERM
# during the pull put .env.prod, .env.digests and the checkout back.
"$realgit" -C "$srv" checkout -q -B prod
cp "$srv/.env.digests" "$work/digests.before"
up STUB_PULL_FAIL=1 -- v0.2.0
check "pull failed: exit 1" all '[ "$code" = 1 ]' 'said "pull failed"'
check "pull failed: .env.digests restored" cmp -s "$srv/.env.digests" "$work/digests.before"
check "pull failed: .env.prod restored" [ "$(sum)" = "$before" ]
check "pull failed: back on the branch" [ "$("$realgit" -C "$srv" symbolic-ref -q --short HEAD)" = prod ]
ds ps
check "pull failed: deploy.sh still works with the old pin" all '[ "$code" = 0 ]' '! said "run deploy.sh pull first"'
state_before=$(cksum <"$srv/.env.upgrade")
up STUB_TERM_ON_PULL=1 -- v0.2.0
check "TERM in pull: exit 130" all '[ "$code" = 130 ]' 'said "interrupted"'
check "TERM in pull: .env.digests restored" cmp -s "$srv/.env.digests" "$work/digests.before"
check "TERM in pull: .env.prod restored" [ "$(sum)" = "$before" ]
check "TERM in pull: checkout restored" [ "$(cur_head)" = "$(commit_of v0.1.2)" ]
check "TERM in pull: no up" all '! logged "^compose up"'
check "TERM in pull: no backup copy left" [ -z "$(find "$srv" -maxdepth 1 -name '.env.prod.bak.*' -newer "$work/digests.before")" ]
check "TERM in pull: .env.upgrade untouched" [ "$(cksum <"$srv/.env.upgrade")" = "$state_before" ]
# A hang-up makes every write to the terminal fail: stderr is /dev/full here.
# The restore must still run, before any message.
: >"$work/calls.log"
out=$(cd "$srv" && env -i PATH="$work/bin:$PATH" HOME="$work" CALLS="$work/calls.log" \
  UPGRADE_POLL=0 STUB_HUP_ON_CHECKOUT="$(commit_of v0.2.0)" sh deploy/upgrade.sh v0.2.0 2>/dev/full)
code=$?
check "HUP with a dead terminal: exit 130" [ "$code" = 130 ]
check "HUP with a dead terminal: the signal came after the checkout" logged "checkout --quiet $(commit_of v0.2.0)"
check "HUP with a dead terminal: .env.prod restored" [ "$(sum)" = "$before" ]
check "HUP with a dead terminal: .env.digests restored" cmp -s "$srv/.env.digests" "$work/digests.before"
check "HUP with a dead terminal: back on the branch" [ "$("$realgit" -C "$srv" symbolic-ref -q --short HEAD)" = prod ]
check "HUP with a dead terminal: .env.upgrade untouched" [ "$(cksum <"$srv/.env.upgrade")" = "$state_before" ]
# A run killed hard (no trap) leaves IMAGE_TAG at the new version while the
# old one runs. The next run takes the running version from .env.digests.log.
sed -i 's/^IMAGE_TAG=.*/IMAGE_TAG=v0.2.0/' "$envf"

# 8. A health failure exits non-zero and says how to roll back.
t0=$(date +%s)
up STUB_UNHEALTHY=api -- v0.2.0
check "unhealthy: exit 1" [ "$code" = 1 ]
check "unhealthy: fails fast, not after the 600s timeout" [ $(($(date +%s) - t0)) -lt 60 ]
check "unhealthy: names the service" said "api(unhealthy)"
check "unhealthy: rollback hint" said "deploy/upgrade.sh --rollback"
check "unhealthy: previous version in hint" said "goes back to v0.1.2"
check "unhealthy: migration warning" said "migrations are forward only"
check "unhealthy: no curl" [ -z "$(grep '^curl' "$work/calls.log")" ]
up STUB_MIGRATE_EXIT=1 -- v0.2.0
check "migrate failed: exit 1" all '[ "$code" = 1 ]' 'said "migrate(exit 1)"' 'said "deploy/upgrade.sh --rollback"'
up STUB_CURL_FAIL=1 -- v0.2.0
check "healthz failed: exit 1" all '[ "$code" = 1 ]' 'said "did not answer 200"' 'said "deploy/upgrade.sh --rollback"'
check "previous is what ran, after a killed run" grep -qx "UPGRADE_PREVIOUS=v0.1.2" "$srv/.env.upgrade"

# 9. --rollback uses the recorded version, and refuses to cross a migration
# without --force. A hotfix tag that is not an ancestor is caught too.
up -- v0.1.3
check "hotfix tag lacking a migration: exit 1" all '[ "$code" = 1 ]' 'said "20261130000000_new.up.sql"'
check "hotfix tag lacking a migration: nothing changed" [ "$(cur_head)" = "$(commit_of v0.2.0)" ]
up -- --rollback
check "rollback across a migration: exit 1" [ "$code" = 1 ]
check "rollback across a migration: names it" said "20261130000000_new.up.sql"
check "rollback across a migration: restore hint" said "restore.md"
check "rollback across a migration: nothing changed" [ "$(cur_head)" = "$(commit_of v0.2.0)" ]
up -- --dry-run --rollback --force
check "rollback dry run: target" all '[ "$code" = 0 ]' 'said "rolling back from v0.2.0 to v0.1.2"'
up UPGRADE_KEEP_BACKUPS=0 -- --rollback --force
check "rollback: exit 0" [ "$code" = 0 ]
check "rollback: recorded target" said "rolling back from v0.2.0 to v0.1.2"
check "rollback: IMAGE_TAG" grep -qx "IMAGE_TAG=v0.1.2" "$envf"
check "rollback: checkout" [ "$(cur_head)" = "$(commit_of v0.1.2)" ]
check "rollback: newer keys reported, kept" all 'said "no longer used.*NEW_REQUIRED"' 'grep -q "^NEW_REQUIRED=filled" "$envf"'
check "rollback: state now points forward" grep -qx "UPGRADE_PREVIOUS=v0.2.0" "$srv/.env.upgrade"
check "old .env.prod.bak copies pruned to 5" [ "$(find "$srv" -maxdepth 1 -name ".env.prod.bak.*" | wc -l)" -le 5 ]
check "UPGRADE_KEEP_BACKUPS=0 falls back to 5, never deletes all" [ "$(find "$srv" -maxdepth 1 -name ".env.prod.bak.*" | wc -l)" -ge 1 ]

# 10. deploy.sh without ENV_FILE: on a server with only .env.prod it uses it
# with compose.prod.yaml; with ./.env (dev, CI) nothing changes.
ds ps
check "deploy.sh .env.prod only: exit 0" [ "$code" = 0 ]
check "deploy.sh .env.prod only: notice" said "using .env.prod with compose.prod.yaml"
check "deploy.sh .env.prod only: prod file" logged "compose ps | .*compose.prod.yaml"
check "deploy.sh ps skips the backup build" all '! logged "^compose build"'
check "deploy.sh .env.prod only: runs the pinned digests" [ -z "$(printf '%s' "$out" | grep 'run deploy.sh pull')" ]
ds pull
check "deploy.sh .env.prod only: pull checks and pins" all '[ "$code" = 0 ]' 'said "pinned v0.1.2"'
printf 'BACKUP_ENABLED=false\n' >"$srv/.env"
ds ps
check "deploy.sh with .env: exit 0" [ "$code" = 0 ]
check "deploy.sh with .env: no notice" [ -z "$(printf '%s' "$out" | grep 'using .env.prod')" ]
check "deploy.sh with .env: no prod file" [ -z "$(grep 'compose.prod.yaml' "$work/calls.log")" ]
rm -f "$srv/.env"
mkdir -p "$srv/deploy/compose" && printf 'BACKUP_ENABLED=false\n' >"$srv/deploy/compose/.env"
ds ps
check "deploy.sh with deploy/compose/.env: dev as before" all '[ "$code" = 0 ]' '! grep -q compose.prod.yaml "$work/calls.log"'

# 11. Help, --status, plain output and the menu.
rm -f "$srv/deploy/compose/.env"
up -- --help
check "help: exit 0 and lists the options" all '[ "$code" = 0 ]' 'said "\-\-status"' 'said "\-\-no-color"' 'said "Exit codes"'
up -- --status
check "status: exit 0" [ "$code" = 0 ]
check "status: versions and services" all 'said "Running now"' 'said "Previous"' 'said "Latest tag"' 'logged "^compose ps | .*ps -a"'
check "status: changes nothing" all '! logged "checkout"' '! logged "^compose up"'
check "piped output has no colour" [ -z "$(printf '%s' "$out" | tr -d '\n' | grep "$(printf '\033')")" ]

# menu <keys>: run with no arguments on a pseudo-terminal, typing keys.
menu() {
  : >"$work/calls.log"
  # shellcheck disable=SC2086 # $2 is an optional VAR=value word
  out=$(cd "$srv" && printf '%b' "$1" | env -i PATH="$work/bin:$PATH" HOME="$work" CALLS="$work/calls.log" \
    TERM=xterm UPGRADE_POLL=0 ${2:-NO_COLOR=} script -qec "sh deploy/upgrade.sh" /dev/null 2>&1)
  code=$?
}
if command -v script >/dev/null 2>&1; then
  menu 'q\n'
  check "menu: opens with no arguments on a terminal" all '[ "$code" = 0 ]' 'said "CRE production upgrade"' 'said "Upgrade to another version"'
  check "menu: colour on a terminal" said "$(printf '\033')\\["
  check "menu: quit changes nothing" all '! logged "checkout"' '! logged "compose pull"'
  menu 'q\n' NO_COLOR=1
  check "menu: NO_COLOR turns colour off" [ -z "$(printf '%s' "$out" | grep "$(printf '\033')\\[3")" ]
  before=$(cur_head)
  menu '2\nv0.1.3\nn\nq\n'
  check "menu: a version shows the plan, then asks" all 'said "Plan (dry run, nothing changed)"' 'said "Upgrade v0.1.2 -> v0.1.3 now?"'
  check "menu: no keeps everything" all '[ "$(cur_head)" = "$before" ]' '! logged "compose pull"'
  cp -p "$envf" "$work/env.keep"
  grep -v '^NEW_REQUIRED=\|^NEW_SECRET=' "$work/env.keep" >"$envf"
  menu '2\nv0.2.0\nn\nq\n'
  check "menu: missing settings offer --add-missing, not the upgrade" all 'said "needs new settings"' '! said "v0.2.0 now?"' '! grep -q "^NEW_REQUIRED=" "$envf"'
  cp -p "$work/env.keep" "$envf"
  menu '2\nv0.1.3\ny\n'
  check "menu: yes upgrades" all '[ "$code" = 0 ]' 'said "v0.1.3 is live"' '[ "$(cur_head)" = "$(commit_of v0.1.3)" ]'
else
  echo "skip menu tests: no script(1)"
fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
