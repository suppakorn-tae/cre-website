#!/bin/sh
# Upgrade (or roll back) production to one release, in one command (IO-245).
# Run on the server, from the repository clone:
#
#   deploy/upgrade.sh v1.4.0            upgrade to v1.4.0
#   deploy/upgrade.sh --rollback        go back to the version that ran before
#   deploy/upgrade.sh --dry-run v1.4.0  print the plan, change nothing
#
# Options:
#   --dry-run       print the plan and the .env.prod changes; change nothing
#                   (it still runs `git fetch --tags` to see the new tags)
#   --rollback      deploy the version recorded by the last upgrade
#   --add-missing   only append new required settings to .env.prod, then stop
#   --force         go to a version that lacks migrations the checkout has
#   --timeout SECS  how long to wait for healthy services (default 600)
#
# Steps: refuse a dirty checkout; fetch tags and check the version and its
# four images; compare .env.prod with the version's env.prod.example; back up
# .env.prod and .env.digests and set IMAGE_TAG; check out the tag;
# init-env.sh --check; pull and pin the digests; record the version that ran
# before in .env.upgrade; up -d; wait for healthy services and for the
# one-shot jobs keys, s3-init and migrate to exit 0; check /api/v1/healthz;
# print a summary. A failure or a signal (HUP, INT, TERM) before up -d puts
# .env.prod, .env.digests and the checkout back; the old version keeps running.
#
# Reads .env.prod from the repository root (ENV_FILE overrides) and always
# runs deploy.sh with compose.prod.yaml, so no exports are needed. Only plain
# KEY=value lines are read (no `export KEY=`; init-env.sh --check refuses them).
# Run it inside tmux or screen, so a dropped SSH session does not stop it.
# Exit codes: 0 done, 1 failed, 2 stopped for the operator (settings to fill),
# 130 interrupted before up -d (state put back).
#
# The whole script runs inside main(): the shell has read it all before
# `git checkout` replaces this file with the new version's copy.
set -eu
umask 077

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
env_file=${ENV_FILE:-$root/.env.prod}
case "$env_file" in /*) ;; *) env_file=$(pwd)/$env_file ;; esac
digest_file=${DIGEST_FILE:-$root/.env.digests}
state_file=${UPGRADE_STATE:-$root/.env.upgrade}
poll=${UPGRADE_POLL:-10}
example_path=deploy/compose/env.prod.example
oneshots="keys s3-init migrate"
images="api worker migrate web"
tag_re='^(v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?|[0-9a-f]{40})$'

say() { printf 'upgrade: %s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }
die() {
  printf 'upgrade: %s\n' "$*" >&2
  exit 1
}

usage() { sed -n '2,31p' "$here/upgrade.sh" | sed 's/^# \{0,1\}//'; }

# Append a newline when the file does not end with one, so an appended line
# is never glued onto the last value.
end_newline() {
  [ ! -s "$1" ] || [ -z "$(tail -c1 "$1")" ] || printf '\n' >>"$1"
}

# The last value of KEY in an env file, or empty.
env_get() {
  [ -f "$2" ] || return 0
  sed -n "s/^$1=//p" "$2" | tail -1 | tr -d '\r'
}

ds() {
  ENV_FILE=$env_file COMPOSE_EXTRA=compose.prod.yaml DIGEST_FILE=$digest_file \
    sh "$root/deploy/backup/deploy.sh" "$@"
}

# ------------------------------------------------------------ env settings

# keys <file>: "A|KEY|para" for an active KEY= line, "C|KEY|para" for a
# commented "# KEY=" placeholder. para numbers the blank-line paragraphs.
keys() {
  awk '
    /^[[:space:]]*$/ { para++; next }
    /^[A-Z][A-Z0-9_]*=/ { sub(/=.*/, ""); print "A|" $0 "|" para; next }
    /^#[[:space:]]?[A-Z][A-Z0-9_]*=/ {
      k = $0; sub(/^#[[:space:]]?/, "", k); sub(/=.*/, "", k); print "C|" k "|" para
    }
  ' "$1" | tr -d '\r'
}

# prose <file> <para>: the comment lines of that paragraph, placeholders left out.
prose() {
  awk -v want="$2" '
    /^[[:space:]]*$/ { para++; next }
    para == want && /^#/ && !/^#[[:space:]]?[A-Z][A-Z0-9_]*=/ { print }
  ' "$1"
}

# line <file> <KEY>: the example line (active or placeholder) for KEY.
line() {
  grep -E "^(#[[:space:]]?)?$2=" "$1" | head -1 | tr -d '\r'
}

# Compare .env.prod with the target's example. Sets need (required keys
# missing), opt (optional keys missing) and gone (active keys the example no
# longer lists), each a space-separated list. A required key counts as
# present only on an active line; an optional one also when commented.
env_diff() {
  ex=$1
  have=$(keys "$env_file" | cut -d'|' -f2 | sort -u)
  have_active=$(keys "$env_file" | grep '^A|' | cut -d'|' -f2 | sort -u)
  exkeys=$(keys "$ex" | cut -d'|' -f2 | sort -u)
  active=$(keys "$ex" | grep '^A|' | cut -d'|' -f2 | awk '!s[$0]++')
  need='' opt='' gone=''
  for k in $active; do
    printf '%s\n' "$have_active" | grep -qx "$k" || need="$need $k"
  done
  for k in $(keys "$ex" | grep '^C|' | cut -d'|' -f2 | awk '!s[$0]++'); do
    printf '%s\n' "$have" | grep -qx "$k" && continue
    printf '%s\n' "$active" | grep -qx "$k" && continue
    opt="$opt $k"
  done
  for k in $(keys "$env_file" | grep '^A|' | cut -d'|' -f2 | sort -u); do
    printf '%s\n' "$exkeys" | grep -qx "$k" || gone="$gone $k"
  done
  need=${need# } opt=${opt# } gone=${gone# }
}

para_of() { keys "$1" | grep "|$2|" | head -1 | cut -d'|' -f3; }

# show <example> <keys...>: each key with its paragraph's comments.
show() {
  ex=$1
  shift
  done_paras=
  for k in "$@"; do
    p=$(para_of "$ex" "$k")
    case " $done_paras " in
      *" $p "*) ;;
      *)
        printf '\n'
        prose "$ex" "$p" | sed 's/^/    /'
        done_paras="$done_paras $p"
        ;;
    esac
    printf '    %s\n' "$(line "$ex" "$k")"
  done
}

hex() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$1"
  else
    od -An -vtx1 -N "$1" /dev/urandom | tr -d ' \n'
  fi
}

# The value --add-missing writes: a placeholder CHANGEME-openssl-rand-hex-N
# is generated the way init-env.sh does (openssl rand -hex N); any other
# value, CHANGEME included, is copied from the example.
fill_value() {
  v=${1#*=}
  case "$v" in
    CHANGEME-openssl-rand-hex-*)
      n=${v#CHANGEME-openssl-rand-hex-}
      case "$n" in '' | *[!0-9]*) printf '%s' "$v" ;; *) hex "$n" ;; esac
      ;;
    *) printf '%s' "$v" ;;
  esac
}

keep_backups=${UPGRADE_KEEP_BACKUPS:-5}
case "$keep_backups" in '' | *[!0-9]* | 0*) keep_backups=5 ;; esac

# Keep the newest few .env.prod.bak.* (they hold secrets); the names sort by time.
prune_backups() {
  for f in $(find "$(dirname "$env_file")" -maxdepth 1 -name "$(basename "$env_file").bak.*" |
    sort | awk -v keep="$keep_backups" '{ a[NR] = $0 } END { for (i = 1; i <= NR - keep; i++) print a[i] }'); do
    rm -f "$f"
  done
}

backed_up=
backup_env() {
  [ -z "$backed_up" ] || return 0
  b=$env_file.bak.$(date -u +%Y%m%d%H%M%S).$$
  cp -p "$env_file" "$b" || die "cannot back up $env_file to $b"
  # Set only once the copy exists, so undo never restores from a missing file.
  backed_up=$b
  say "backed up $(basename "$env_file") to $backed_up"
}

# append <example> <commented:0|1> <header> <keys...>
append_keys() {
  ex=$1 commented=$2 header=$3
  shift 3
  end_newline "$env_file"
  {
    printf '\n# %s\n' "$header"
    done_paras=
    for k in "$@"; do
      p=$(para_of "$ex" "$k")
      case " $done_paras " in
        *" $p "*) ;;
        *)
          prose "$ex" "$p"
          done_paras="$done_paras $p"
          ;;
      esac
      l=$(line "$ex" "$k")
      if [ "$commented" = 1 ]; then
        printf '# %s=%s\n' "$k" "${l#*=}"
      else
        printf '%s=%s\n' "$k" "$(fill_value "$l")"
      fi
    done
  } >>"$env_file"
}

# Rewrite IMAGE_TAG in place. Other lines and the file mode stay as they are.
set_tag() {
  tmp=$(mktemp "$env_file.XXXXXX")
  if grep -q '^IMAGE_TAG=' "$env_file"; then
    awk -v t="$1" '/^IMAGE_TAG=/ { print "IMAGE_TAG=" t; next } { print }' "$env_file" >"$tmp"
  else
    cat "$env_file" >"$tmp"
    end_newline "$tmp"
    printf 'IMAGE_TAG=%s\n' "$1" >>"$tmp"
  fi
  cat "$tmp" >"$env_file"
  rm -f "$tmp"
}

# ------------------------------------------------------------------ checks

# commit_of <version>: the commit a tag or full SHA names, or nothing.
commit_of() {
  if printf '%s' "$1" | grep -Eq '^[0-9a-f]{40}$'; then
    git -C "$root" rev-parse -q --verify "$1^{commit}" 2>/dev/null || true
  else
    git -C "$root" rev-parse -q --verify "refs/tags/$1^{commit}" 2>/dev/null || true
  fi
}

check_images() {
  reg=$1 tag=$2
  if docker buildx version >/dev/null 2>&1; then
    how="docker buildx imagetools inspect"
  elif docker manifest --help >/dev/null 2>&1; then
    how="docker manifest inspect"
  else
    say "cannot look up images without buildx or docker manifest; pull will"
    return 0
  fi
  missing=
  for i in $images; do
    # shellcheck disable=SC2086
    $how "$reg/cre-$i:$tag" >/dev/null 2>&1 || missing="$missing cre-$i"
  done
  [ -z "$missing" ] || die "no images for $tag in $reg:$missing.
  The release build may still be running or may have failed:
    gh run list --workflow release.yml --limit 3
  Or the registry login expired: docker login ghcr.io"
  say "images for $tag found in $reg"
}

# Poll compose until every service is healthy and the one-shot jobs exited 0.
wait_healthy() {
  deadline=$(($(date +%s) + timeout))
  while :; do
    ps=$(ds ps -a --format 'svc|{{.Service}}|{{.State}}|{{.Health}}|{{.ExitCode}}' 2>/dev/null |
      grep '^svc|') || ps=
    pending='' failed='' seen=''
    while IFS='|' read -r _ svc st health code; do
      [ -n "$svc" ] || continue
      seen="$seen $svc"
      case " $oneshots " in
        *" $svc "*)
          case "$st" in
            exited) [ "$code" = 0 ] || failed="$failed $svc(exit $code)" ;;
            *) pending="$pending $svc($st)" ;;
          esac
          ;;
        *)
          case "$st:$health" in
            running:healthy | running:) ;;
            # Docker reports unhealthy only after the retries of the health
            # check ran out (and after start_period), so it is final enough.
            running:unhealthy) failed="$failed $svc(unhealthy)" ;;
            exited:* | dead:*) failed="$failed $svc($st)" ;;
            *) pending="$pending $svc(${health:-$st})" ;;
          esac
          ;;
      esac
    done <<EOF
$ps
EOF
    for j in $oneshots; do
      case " $seen " in *" $j "*) ;; *) pending="$pending $j(missing)" ;; esac
    done
    if [ -n "$failed" ]; then
      say "failed:$failed"
      return 1
    fi
    if [ -z "$pending" ]; then
      say "all services healthy; keys, s3-init and migrate exited 0"
      return 0
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      say "still not ready after ${timeout}s:$pending"
      return 1
    fi
    say "waiting for:$pending"
    sleep "$poll"
  done
}

check_health() {
  base=$(env_get PUBLIC_BASE_URL "$env_file")
  if [ -z "$base" ]; then
    say "PUBLIC_BASE_URL is empty; using the api container health check"
    ds exec -T api /usr/local/bin/api healthcheck https://api:4000/healthz
    return
  fi
  url=${base%/}/api/v1/healthz
  n=0
  while [ "$n" -lt 6 ]; do
    if curl -fsS --max-time 10 "$url" >/dev/null; then
      say "$url answers 200"
      return 0
    fi
    n=$((n + 1))
    sleep "$poll"
  done
  say "$url did not answer 200"
  return 1
}

fail_after_up() {
  cat >&2 <<EOF

upgrade: $1. $to is deployed but not healthy.
  Look:      deploy/backup/deploy.sh ps -a
             deploy/backup/deploy.sh logs --tail 50 <service>
  Roll back: deploy/upgrade.sh --rollback   (goes back to ${from:-the previous version})
  If $to ran a new migration, going back to the old images is not enough
  (migrations are forward only): restore from backup (docs/runbooks/restore.md)
  or ship a fix forward.
EOF
  exit 1
}

running_version() {
  r=
  if [ -f "$digest_file.log" ]; then
    r=$(tail -1 "$digest_file.log" | sed -n 's/.* tag=\([^ ]*\) .*/\1/p')
  fi
  [ -n "$r" ] || r=$(env_get IMAGE_TAG "$env_file")
  printf '%s' "$r"
}

previous_version() {
  p=$(env_get UPGRADE_PREVIOUS "$state_file")
  if [ -z "$p" ] && [ -f "$digest_file.log" ]; then
    # The runbook rule: from the bottom, the first tag that differs from now.
    p=$(sed -n 's/.* tag=\([^ ]*\) .*/\1/p' "$digest_file.log" |
      awk -v cur="$1" '{ a[NR] = $0 } END { for (i = NR; i > 0; i--) if (a[i] != cur) { print a[i]; exit } }')
  fi
  printf '%s' "$p"
}

# -------------------------------------------------------------------- main

main() {
  dry=0 rollback=0 add_missing=0 force=0 to=
  timeout=${UPGRADE_TIMEOUT:-600}
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) dry=1 ;;
      --rollback) rollback=1 ;;
      --add-missing) add_missing=1 ;;
      --force) force=1 ;;
      --timeout)
        [ $# -gt 1 ] || die "--timeout needs seconds"
        timeout=$2
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      -*) die "unknown option $1 (see deploy/upgrade.sh --help)" ;;
      *)
        [ -z "$to" ] || die "give one version"
        to=$1
        ;;
    esac
    shift
  done
  case "$timeout" in '' | *[!0-9]*) die "--timeout must be whole seconds" ;; esac

  [ -f "$env_file" ] || die "$env_file not found. Create it once with deploy/init-env.sh (deploy runbook, Secrets)."
  # The version that runs now: the last deploy in the log (what `up` really
  # started), not IMAGE_TAG, which an interrupted run may have left changed.
  from=$(running_version)
  reg=$(env_get IMAGE_REGISTRY "$env_file")
  [ -n "$reg" ] || die "IMAGE_REGISTRY is empty in $env_file"

  if [ "$rollback" = 1 ]; then
    [ -z "$to" ] || die "--rollback takes no version; it uses the recorded one"
    to=$(previous_version "$from")
    [ -n "$to" ] || die "no previous version recorded in $state_file or $digest_file.log; give one: deploy/upgrade.sh vX.Y.Z"
    say "rolling back from ${from:-?} to $to"
  fi
  [ -n "$to" ] || {
    usage >&2
    exit 1
  }
  printf '%s' "$to" | grep -Eq "$tag_re" ||
    die "'$to' is not a release version (v1.4.0) or a full 40-character SHA"

  step "Checkout"
  dirty=$(git -C "$root" status --porcelain --untracked-files=no)
  if [ -n "$dirty" ]; then
    cat >&2 <<EOF
upgrade: the checkout has local changes:
$(printf '%s\n' "$dirty" | sed 's/^/    /')
  The new version's files must replace them. Settings belong in .env.prod.
  Keep the changes aside:  git stash push -m "before $to"   (git stash show -p to see them)
  Or throw them away:      git checkout -- <file>           (or: git reset --hard)
  Then run deploy/upgrade.sh again.
EOF
    exit 1
  fi
  old_head=$(git -C "$root" rev-parse HEAD)
  # Undo returns to the branch if the clone was on one, else to the commit.
  old_ref=$(git -C "$root" symbolic-ref -q --short HEAD) || old_ref=$old_head
  git -C "$root" fetch --quiet --tags || die "git fetch --tags failed"
  commit=$(commit_of "$to")
  if [ -z "$commit" ]; then
    die "unknown version $to: no such tag after git fetch --tags. Latest tags:
$(git -C "$root" tag --sort=-v:refname | head -5 | sed 's/^/    /')"
  fi
  say "$to is commit $commit (now at $old_head)"

  # Forward-only migrations: going to a version that lacks a migration the
  # checkout has is not a rollback. This holds whatever the ancestry, so a
  # hotfix tag cut from an older release is caught too.
  if [ "$commit" != "$old_head" ]; then
    newer=$(git -C "$root" diff --name-only --diff-filter=A "$commit" "$old_head" -- backend/migrations)
    if [ -n "$newer" ]; then
      printf 'upgrade: the checkout has migrations that %s lacks:\n%s\n' \
        "$to" "$(printf '%s\n' "$newer" | sed 's/^/    /')" >&2
      if [ "$force" = 1 ]; then
        say "--force: going on. The database keeps the newer schema."
      else
        cat >&2 <<EOF
  Migrations are forward only. If they ran, the old images may not work with
  the newer schema: restore from backup (docs/runbooks/restore.md) or ship a
  fix forward. If you are sure the old version works with it, add --force.
EOF
        exit 1
      fi
    fi
  fi

  step "Images"
  check_images "$reg" "$to"

  step "Settings ($(basename "$env_file") against $to's env.prod.example)"
  ex=$(mktemp)
  trap 'rm -f "$ex"' EXIT
  git -C "$root" show "$commit:$example_path" >"$ex" 2>/dev/null ||
    die "$to has no $example_path"
  env_diff "$ex"
  [ -z "$gone" ] || say "not in env.prod.example (no longer used, or added by hand), left as is: $gone"
  if [ -n "$opt" ]; then
    say "new optional settings in this version (defaults apply while commented):"
    # shellcheck disable=SC2086
    show "$ex" $opt
  fi
  if [ -n "$need" ]; then
    say "new required settings in $to, missing from $(basename "$env_file"):"
    # shellcheck disable=SC2086
    show "$ex" $need
  fi
  [ -n "$need$opt$gone" ] || say "every setting of $to is in $(basename "$env_file")"

  if [ "$dry" = 1 ]; then
    step "Plan (dry run, nothing changed)"
    [ -z "$need" ] || say "STOP: add the required settings first (deploy/upgrade.sh --add-missing $to)"
    [ -z "$opt" ] || say "append the optional settings above, commented"
    say "back up $(basename "$env_file"), set IMAGE_TAG ${from:-?} -> $to"
    say "git checkout $to"
    say "init-env.sh --check, deploy.sh pull, deploy.sh up -d"
    say "wait up to ${timeout}s for healthy services and keys, s3-init, migrate to exit 0"
    say "check $(env_get PUBLIC_BASE_URL "$env_file")/api/v1/healthz, record ${from:-?} as the previous version"
    exit 0
  fi

  if [ "$add_missing" = 1 ] && [ -z "$need" ]; then
    say "--add-missing: nothing required is missing; run deploy/upgrade.sh $to to upgrade"
    exit 0
  fi
  if [ -n "$need" ]; then
    if [ "$add_missing" = 1 ]; then
      backup_env
      # shellcheck disable=SC2086
      append_keys "$ex" 0 "added by upgrade.sh $to on $(date -u +%Y-%m-%d)" $need
      cat >&2 <<EOF

upgrade: appended to $env_file: $need
  Generated secrets are filled in; replace every CHANGEME, then run
  bash deploy/init-env.sh --check $env_file and deploy/upgrade.sh $to again.
EOF
    else
      cat >&2 <<EOF

upgrade: stopped before any change. Add the settings above to $env_file
  (by hand, or deploy/upgrade.sh --add-missing $to appends them for you),
  then run deploy/upgrade.sh $to again.
EOF
    fi
    exit 2
  fi

  # Until up -d starts, a failure or a signal puts .env.prod, .env.digests
  # (deploy.sh pull pins before compose pulls) and the checkout back.
  digests_saved=$(mktemp)
  trap 'rm -f "$ex" "$digests_saved"' EXIT
  had_digests=0
  if [ -f "$digest_file" ]; then
    cp -p "$digest_file" "$digests_saved"
    had_digests=1
  fi
  undone=0
  # Restore first and print last: after an SSH hang-up every write to the
  # terminal fails, so no print may stop the restore (set +e, || true).
  undo() {
    [ "$undone" = 0 ] || return 0
    undone=1
    set +e
    restored=1
    if [ -n "$backed_up" ] && [ -s "$backed_up" ]; then
      if cat "$backed_up" >"$env_file"; then rm -f "$backed_up"; else restored=0; fi
    elif [ -n "$backed_up" ]; then
      restored=0
    fi
    if [ "$had_digests" = 1 ]; then
      cat "$digests_saved" >"$digest_file" || restored=0
    else
      rm -f "$digest_file"
    fi
    git -C "$root" checkout --quiet "$old_ref" 2>/dev/null
    git_ok=$?
    if [ "$restored" = 1 ]; then
      say "put back $(basename "$env_file") and $(basename "$digest_file");" \
        "${from:-the old version} keeps running" >&2 || true
    else
      say "could not put back $env_file from $backed_up; copy it back by hand" >&2 || true
    fi
    if [ "$git_ok" = 0 ]; then
      say "checked out $old_ref again" >&2 || true
    else
      say "could not check out $old_ref again; run: git -C $root checkout $old_ref" >&2 || true
    fi
  }
  trap 'set +e; trap - HUP INT TERM; undo; say "interrupted" >&2 || true; exit 130' HUP INT TERM

  backup_env
  if [ -n "$opt" ]; then
    # shellcheck disable=SC2086
    append_keys "$ex" 1 "added by upgrade.sh $to on $(date -u +%Y-%m-%d) (optional; defaults apply)" $opt
    say "appended the optional settings, commented"
  fi
  set_tag "$to"
  say "IMAGE_TAG ${from:-?} -> $to"

  git -C "$root" checkout --quiet "$commit" || {
    undo
    die "git checkout $to failed"
  }
  say "checked out $to"

  step "Check $(basename "$env_file")"
  bash "$root/deploy/init-env.sh" --check "$env_file" || {
    undo
    die "$env_file failed the check above; fix it and run deploy/upgrade.sh $to again"
  }

  step "Pull and pin"
  ds pull --ignore-buildable || {
    undo
    die "pull failed. Missing images: wait for the release build (gh run list --workflow release.yml). Denied: docker login ghcr.io."
  }

  # From here containers change: no more undo, only the rollback hint. The
  # state is written after that point, so an undone run never changes it.
  trap - HUP INT TERM
  if [ "$from" != "$to" ]; then
    {
      echo "# Written by deploy/upgrade.sh. Do not edit."
      echo "UPGRADE_PREVIOUS=$from"
      echo "UPGRADE_CURRENT=$to"
      echo "UPGRADE_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    } >"$state_file"
  fi
  prune_backups

  step "Start"
  ds up -d || fail_after_up "deploy.sh up -d failed"

  step "Wait for services (up to ${timeout}s)"
  wait_healthy || fail_after_up "services are not healthy"

  step "Health"
  check_health || fail_after_up "the health check failed"

  step "Done"
  say "previous version: ${from:-?}"
  say "now running:      $to (commit $commit)"
  grep '^IMAGE_DIGEST_' "$digest_file" | sed 's/^/    /'
  say "go back with: deploy/upgrade.sh --rollback (to ${from:-?})"
}

main "$@"
exit $?
