#!/bin/sh
# grant-admin.sh against a real Postgres with every migration applied.
# Needs Docker; skips (exit 0) without it.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
script="$root/deploy/grant-admin.sh"
image=${GRANT_ADMIN_TEST_IMAGE:-postgres:19.0-trixie}
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "skip: no docker"
  exit 0
fi
work=$(mktemp -d)
name="grant-admin-test-$$"
trap 'docker rm -f "$name" >/dev/null 2>&1; rm -rf "$work"' EXIT
fails=0

docker run -d --name "$name" -e POSTGRES_USER=cre_owner -e POSTGRES_PASSWORD=x -e POSTGRES_DB=cre "$image" >/dev/null
i=0
until docker exec "$name" pg_isready -U cre_owner -d cre >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -lt 60 ] || { echo "postgres did not start"; exit 1; }
  sleep 1
done
sleep 2
for f in "$root"/backend/migrations/*.up.sql; do
  docker exec -i "$name" psql -X -q -v ON_ERROR_STOP=1 -U cre_owner -d cre <"$f" >/dev/null ||
    { echo "migration failed: $f"; exit 1; }
done
q() { docker exec -i "$name" psql -X -q -t -A -U cre_owner -d cre -c "$1"; }
q "INSERT INTO account (id, email, status, pseudonym, terms_accepted_at, password_hash) VALUES (gen_random_uuid(), 'user@example.com', 'active', 'p1', now(), 'x'), (gen_random_uuid(), 'Admin@Example.com', 'active', 'p2', now(), 'x')" >/dev/null ||
  { echo "seed failed"; exit 1; }
q "UPDATE account SET role = 'admin' WHERE email = 'admin@example.com'" >/dev/null

# Stand-in for deploy.sh: "exec -T db <cmd...>" runs <cmd...> in the test db.
cat >"$work/ds.sh" <<STUB
#!/bin/sh
shift 3
exec docker exec -i "$name" "\$@"
STUB
printf 'POSTGRES_USER=cre_owner\nPOSTGRES_DB=cre\n' >"$work/env"

run() {
  out=$(ENV_FILE="$work/env" GRANT_ADMIN_DEPLOY_SH="$work/ds.sh" sh "$script" "$@" 2>&1)
  code=$?
}
check() {
  name_=$1
  shift
  if "$@"; then echo "ok   $name_"; else
    echo "FAIL $name_: exit $code: $out"
    fails=$((fails + 1))
  fi
}
has() { printf '%s' "$out" | grep -q "$1"; }

run --yes USER@example.com
check "promotes an active user (any case)" [ "$code" = 0 ]
check "says it is done" has "is now an admin"
check "role is admin" [ "$(q "SELECT role FROM account WHERE email = 'user@example.com'")" = admin ]
check "one audit row" [ "$(q "SELECT count(*) FROM audit_log WHERE action = 'user_role_change' AND old_value = '{\"role\": \"user\"}' AND new_value = '{\"role\": \"admin\"}' AND request_id LIKE 'grant-admin.sh %'")" = 1 ]

run --yes user@example.com
check "already admin exits 0" [ "$code" = 0 ]
check "already admin says so" has "already an admin"
check "no second audit row" [ "$(q "SELECT count(*) FROM audit_log")" = 1 ]

run --yes nobody@example.com
check "missing account exits 1" [ "$code" = 1 ]
check "missing account says sign up" has "sign up"

q "INSERT INTO account (id, email, status, pseudonym, terms_accepted_at, password_hash) VALUES (gen_random_uuid(), 'off@example.com', 'deactivated', 'p3', now(), 'x')" >/dev/null
run --yes off@example.com
check "inactive account exits 1" [ "$code" = 1 ]
check "inactive account not promoted" [ "$(q "SELECT role FROM account WHERE email = 'off@example.com'")" = user ]

run --yes "x'); DROP TABLE account; --@example.com"
check "quote in e-mail refused" [ "$code" = 2 ]
run --yes not-an-email
check "bad e-mail refused" [ "$code" = 2 ]
out=$(printf 'user2@example.com\nn\n' | ENV_FILE="$work/env" GRANT_ADMIN_DEPLOY_SH="$work/ds.sh" sh "$script" 2>&1)
code=$?
check "prompts and stops on no" [ "$code" = 1 ]
check "the table is still there" [ "$(q "SELECT count(*) FROM account")" = 3 ]

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
