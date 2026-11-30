#!/bin/sh
# Make an existing, active account an admin, and record it in the audit log.
#
#   deploy/grant-admin.sh                      asks for the e-mail
#   deploy/grant-admin.sh you@example.com      takes it from the argument
#   deploy/grant-admin.sh --yes you@example.com  no confirmation prompt
#
# Use it for the first admin of a new site, when nobody can use the admin
# users page yet. Later admins: an admin changes the role at /admin/users.
#
# The account must have signed up and verified its e-mail first. The change
# and its audit row are written in one transaction; the audit row names the
# account itself as the actor and "grant-admin.sh" as the request id, because
# no admin made the change.
#
# Env file: ENV_FILE (default ./.env.prod at the repository root). Runs psql in
# the db container through deploy/backup/deploy.sh with compose.prod.yaml.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
env_file=${ENV_FILE:-$root/.env.prod}

yes=0
email=
while [ $# -gt 0 ]; do
  case "$1" in
    -y | --yes) yes=1 ;;
    -h | --help)
      sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*)
      echo "grant-admin: unknown option $1" >&2
      exit 2
      ;;
    *) email=$1 ;;
  esac
  shift
done

if [ -z "$email" ]; then
  printf 'E-mail of the account to make admin: '
  read -r email || true
fi
email=$(printf '%s' "$email" | tr -d '[:space:]')
case "$email" in
  *@*.*) ;;
  *)
    echo "grant-admin: \"$email\" is not an e-mail address" >&2
    exit 2
    ;;
esac
case "$email" in
  *"'"* | *\\* | *'"'*)
    echo "grant-admin: the e-mail contains a quote or backslash" >&2
    exit 2
    ;;
esac

[ -f "$env_file" ] || {
  echo "grant-admin: $env_file not found (set ENV_FILE)" >&2
  exit 1
}
env_get() { sed -n "s/^$1=//p" "$env_file" | tail -1 | tr -d '\r'; }
db_user=$(env_get POSTGRES_USER)
db_name=$(env_get POSTGRES_DB)
db_user=${db_user:-cre_owner}
db_name=${db_name:-cre}

if [ "$yes" -ne 1 ]; then
  printf 'Make %s an admin? [y/N] ' "$email"
  read -r answer || true
  case "$answer" in
    y | Y | yes | YES) ;;
    *)
      echo "grant-admin: nothing changed"
      exit 1
      ;;
  esac
fi

request_id="grant-admin.sh $(hostname 2>/dev/null || echo host) $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# One transaction: lock the account, set the role, write the audit row.
# If the account changed after the first check, the INSERT returns no row,
# \gset fails, ON_ERROR_STOP rolls back and psql exits non-zero.
# The values reach psql as variables (:'email'), never pasted into the SQL.
sql="\\set ON_ERROR_STOP on
BEGIN;
SELECT CASE
  WHEN NOT EXISTS (SELECT 1 FROM account WHERE email = :'email')
    THEN 'missing'
  WHEN EXISTS (SELECT 1 FROM account WHERE email = :'email' AND status <> 'active')
    THEN 'inactive'
  WHEN EXISTS (SELECT 1 FROM account WHERE email = :'email' AND role = 'admin')
    THEN 'already'
  ELSE 'ok' END AS state \\gset
SELECT :'state' = 'ok' AS go \\gset
\\if :go
WITH t AS (
  SELECT id, role FROM account WHERE email = :'email' AND status = 'active' FOR UPDATE
), u AS (
  UPDATE account a SET role = 'admin' FROM t WHERE a.id = t.id RETURNING a.id, t.role AS old_role
)
INSERT INTO audit_log (admin_id, action, target_type, target_id, old_value, new_value, request_id)
SELECT id, 'user_role_change', 'account', id::text,
       jsonb_build_object('role', old_role), jsonb_build_object('role', 'admin'), :'reqid'
FROM u
RETURNING 'ok' AS state \\gset
\\endif
COMMIT;
\\echo RESULT :state
"

out=$(printf '%s\n' "$sql" | ENV_FILE=$env_file COMPOSE_EXTRA=${COMPOSE_EXTRA:-compose.prod.yaml} \
  sh "${GRANT_ADMIN_DEPLOY_SH:-$root/deploy/backup/deploy.sh}" exec -T db \
  psql -X -q -t -A -v email="$email" -v reqid="$request_id" -U "$db_user" -d "$db_name") || {
  echo "grant-admin: psql failed; nothing changed" >&2
  printf '%s\n' "$out" >&2
  exit 1
}

case "$out" in
  *"RESULT ok"*)
    echo "grant-admin: $email is now an admin (audit log: user_role_change, request id \"$request_id\")"
    echo "grant-admin: reload the site and open /admin/users"
    ;;
  *"RESULT already"*)
    echo "grant-admin: $email is already an admin; nothing changed"
    ;;
  *"RESULT inactive"*)
    echo "grant-admin: $email is not active (deactivated or deleted); nothing changed" >&2
    exit 1
    ;;
  *"RESULT missing"*)
    echo "grant-admin: no account with $email; sign up and verify the e-mail first" >&2
    exit 1
    ;;
  *)
    echo "grant-admin: unexpected answer from psql; check the role at /admin/users" >&2
    printf '%s\n' "$out" >&2
    exit 1
    ;;
esac
