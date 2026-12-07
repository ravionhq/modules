#!/usr/bin/env bash
# Runtime check for templates/load_env_file.sh.tpl: values in the app env
# file must be exported literally (Docker --env-file semantics), not
# evaluated by the shell. Regression test for ENG-5659, where a database
# URL containing '&' was split by `. env-file`.
#
# Usage: tests/env_file_load_test.sh
set -euo pipefail

MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

ENV_FILE="$WORK_DIR/app.env"
# Render the template the way templatefile() does: substitute the path and
# unescape $${ to ${.
sed -e "s|\${env_file_path}|$ENV_FILE|g" -e 's|\$\${|${|g' \
  "$MODULE_DIR/templates/load_env_file.sh.tpl" > "$WORK_DIR/load.sh"

cat > "$ENV_FILE" <<'ENV'
DATABASE_URL=postgres://u:p@db:5432/app?sslmode=require&connect_timeout=10
WITH_SPACES=hello world; echo injected
WITH_DOLLAR=$HOME and `id` and "quotes" and 'single'
EQUALS=a=b=c
RVN_ENV_LINE=kept
line=also kept
EMPTY=

# comment line
PORT=8080
ENV
printf 'NO_TRAILING_NEWLINE=last' >> "$ENV_FILE"

OUT=$(bash -c "set -euo pipefail; . '$WORK_DIR/load.sh'; env" 2>&1)

# A file with no assignments must be a no-op (not print the export list).
printf '# only a comment\n' > "$WORK_DIR/empty.env"
sed -e "s|\${env_file_path}|$WORK_DIR/empty.env|g" -e 's|\$\${|${|g' \
  "$MODULE_DIR/templates/load_env_file.sh.tpl" > "$WORK_DIR/load-empty.sh"
EMPTY_OUT=$(bash -c "set -euo pipefail; . '$WORK_DIR/load-empty.sh'" 2>&1)
if [ -n "$EMPTY_OUT" ]; then
  echo "FAIL: loading an env file without assignments printed output: $EMPTY_OUT" >&2
  exit 1
fi

expect() {
  if ! grep -qxF -- "$1" <<<"$OUT"; then
    echo "FAIL: expected exported '$1'" >&2
    echo "$OUT" >&2
    exit 1
  fi
}

expect 'DATABASE_URL=postgres://u:p@db:5432/app?sslmode=require&connect_timeout=10'
expect 'WITH_SPACES=hello world; echo injected'
expect 'WITH_DOLLAR=$HOME and `id` and "quotes" and '"'"'single'"'"
expect 'EQUALS=a=b=c'
# Names a loader might use internally must survive (review feedback on #333).
expect 'RVN_ENV_LINE=kept'
expect 'line=also kept'
expect 'EMPTY='
expect 'PORT=8080'
expect 'NO_TRAILING_NEWLINE=last'
if grep -q '^injected$' <<<"$OUT"; then
  echo "FAIL: env value was executed" >&2
  exit 1
fi
echo "PASS: env file values are exported literally"
