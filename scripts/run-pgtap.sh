#!/usr/bin/env bash
# Run the pgTAP database tests against the Supabase project in .env.
#
#   ./scripts/run-pgtap.sh
#
# Reads connection parts from .env (SUPABASE_DB_HOST/PORT/USER/NAME/PASSWORD),
# ensures the pgtap extension exists, and runs every supabase/tests/*.sql file.
# Each test file wraps itself in BEGIN/ROLLBACK, so the database is never
# mutated. Exit code is non-zero if any assertion fails.
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ ! -f .env ]]; then echo "ERROR: .env not found" >&2; exit 1; fi
get() { grep -E "^$1=" .env | head -1 | cut -d= -f2-; }

export PGPASSWORD="$(get SUPABASE_DB_PASSWORD)"
H="$(get SUPABASE_DB_HOST)"; P="$(get SUPABASE_DB_PORT)"
U="$(get SUPABASE_DB_USER)"; D="$(get SUPABASE_DB_NAME)"
# -A -t => unaligned, tuples-only, so pgTAP prints raw "ok N -"/"not ok N -"
# lines at column 0 (parseable as TAP instead of wrapped in a psql table).
PSQL=(psql -h "$H" -p "$P" -U "$U" -d "$D" -X -q -A -t -v ON_ERROR_STOP=1)

echo "==> ensuring pgtap extension"
"${PSQL[@]}" -c "create extension if not exists pgtap with schema extensions;" >/dev/null

out="$(mktemp)"
trap 'rm -f "$out"' EXIT

echo "==> running tests"
for f in supabase/tests/[0-9]*.sql; do
  echo "---- $f ----"
  # Make pgtap functions resolvable, then run the file.
  "${PSQL[@]}" -c "set search_path = public, extensions;" -f "$f" | tee -a "$out"
done

echo
if grep -qE '^not ok' "$out"; then
  echo "RESULT: FAIL — $(grep -cE '^not ok' "$out") failing assertion(s)"
  exit 1
fi
echo "RESULT: PASS — $(grep -cE '^ok ' "$out") assertion(s) passed"
