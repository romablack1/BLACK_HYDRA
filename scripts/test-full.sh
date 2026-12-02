#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

WORKERS="${BH_TEST_CONCURRENCY:-16}"
if ! [[ "$WORKERS" =~ ^[1-9][0-9]*$ ]]; then
  echo "BH_TEST_CONCURRENCY must be a positive integer; got: $WORKERS" >&2
  exit 2
fi

STAMP="$(date +%Y%m%d_%H%M%S)"
OUT="$ROOT/audit_reports/test_runs/$STAMP"
mkdir -p "$OUT"

echo "============================================================"
echo " BLACK HYDRA — FULL TEST SUITE"
echo " Project: $ROOT"
echo " Test concurrency: $WORKERS"
echo " Output: $OUT"
echo "============================================================"

echo
echo "[1/4] Format only the added tests and tools"
dart format test/extended test/widget test/support
python3 -c 'import ast; ast.parse(open("tool/coverage_summary.py", encoding="utf-8").read())'

echo
echo "[2/4] Resolve locked dependencies"
flutter pub get --enforce-lockfile 2>&1 | tee "$OUT/pub-get.log"

echo
echo "[3/4] Analyze Dart source and tests"
set +e
flutter analyze lib test 2>&1 | tee "$OUT/flutter-analyze.log"
ANALYZE_RC=${PIPESTATUS[0]}
set -e

if grep -Eq '(^|[[:space:]])(error|warning) •' "$OUT/flutter-analyze.log"; then
  echo "Analyzer found at least one error or warning." >&2
  exit 3
fi

if [[ "$ANALYZE_RC" -ne 0 ]]; then
  if grep -q 'info •' "$OUT/flutter-analyze.log"; then
    echo "Analyzer returned a non-zero code because of info-level lints only."
    echo "No analyzer errors or warnings were found."
  else
    echo "Analyzer failed; inspect $OUT/flutter-analyze.log" >&2
    exit "$ANALYZE_RC"
  fi
fi

echo
echo "[4/4] Run the complete Flutter suite with LCOV coverage"
flutter test \
  --concurrency="$WORKERS" \
  --reporter expanded \
  --coverage \
  2>&1 | tee "$OUT/flutter-test.log"

python3 tool/coverage_summary.py \
  --lcov coverage/lcov.info \
  --out "$OUT/coverage-summary.txt" \
  | tee "$OUT/coverage-summary-console.log"

{
  echo "BLACK HYDRA TEST RUN"
  echo "Date: $(date --iso-8601=seconds)"
  echo "Project: $ROOT"
  echo "Workers: $WORKERS"
  echo "Flutter analyze: no errors/warnings (info-only is reported separately)"
  echo "Flutter tests: PASS"
  echo "Coverage file: coverage/lcov.info"
  echo "Detailed output: $OUT"
} | tee "$OUT/RESULT.txt"

echo
echo "TEST SUITE PASSED. Result: $OUT/RESULT.txt"
