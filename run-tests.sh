#!/usr/bin/env bash
# Run every suite.  Needs a gen1recomp checkout for the engine:
#
#   ./run-tests.sh                       finds ../gen1recomp automatically
#   GEN1RECOMP=/path/to/game ./run-tests.sh
#
# Suites that need an imported ROM skip themselves rather than failing, so
# this is safe on a fresh clone.
set -uo pipefail
cd "$(dirname "$0")"

LUA=${LUA:-luajit}
command -v "$LUA" >/dev/null 2>&1 || {
  echo "no '$LUA' on PATH (brew install luajit)" >&2; exit 2; }

failed=0
for suite in tests/smart_ai_*_test.lua; do
  printf '%-34s ' "$(basename "$suite")"
  out=$("$LUA" "$suite" 2>&1)
  line=$(printf '%s\n' "$out" | grep -E 'checks passed|FAILURES|^skipped' | tail -1)
  echo "${line:-NO OUTPUT}"
  printf '%s\n' "$out" | grep -q 'FAILURES' && { failed=1; printf '%s\n' "$out" | grep '^FAIL'; }
done

echo
if [ "$failed" -eq 0 ]; then echo "ALL SUITES PASSED"; else echo "FAILURES"; fi
exit "$failed"
