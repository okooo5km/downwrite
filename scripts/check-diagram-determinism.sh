#!/usr/bin/env bash
# Spec R2: the diagram SVGs are the same bytes in every process launch. Runs the golden test (every fixture's SVG
# against the committed `Tests/Fixtures/diagrams/golden/*.svg`) in RUNS separate `swift test` launches (default 5) and
# checks that each passes and prints the same hash over all SVGs. Opens no window.
# Usage: scripts/check-diagram-determinism.sh [runs]
set -euo pipefail
cd "$(dirname "$0")/.."
RUNS="${1:-5}"
swift build --build-tests >/dev/null
hashes=()
for i in $(seq 1 "$RUNS"); do
  out="$(swift test --skip-build --filter DownwriteDiagramsTests.GoldenTests 2>&1)" || { echo "$out" | grep -E "error|failed" | head -20; echo "run $i: FAILED"; exit 1; }
  h="$(echo "$out" | sed -n 's/.*GOLDEN-HASH: \([0-9a-f]*\).*/\1/p' | head -1)"
  [ -n "$h" ] || { echo "run $i: no GOLDEN-HASH line"; exit 1; }
  echo "run $i: passed, hash $h"
  hashes+=("$h")
done
first="${hashes[0]}"
for h in "${hashes[@]}"; do
  [ "$h" = "$first" ] || { echo "hashes differ between launches"; exit 1; }
done
echo "OK: $RUNS launches, identical SVG bytes (hash $first), all equal to the committed goldens"
