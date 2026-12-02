#!/bin/zsh
# Speed check for the Rust core (docs/PERF.md): lists a 100,000-item folder
# and fails if the bulk backend's median is over the budget.
#
#   scripts/perf.sh            100,000 items, budget 150 ms
#   scripts/perf.sh 20000 40   20,000 items, budget 40 ms
set -euo pipefail

ROOT="${0:A:h:h}"
COUNT="${1:-100000}"
BUDGET_MS="${2:-150}"
DIR="${TMPDIR:-/tmp}/filofinder-perf-$COUNT"
export PATH="$HOME/.cargo/bin:$PATH"

cd "$ROOT/core"
cargo build --release -q -p filofinder-core --example list_bench
BENCH="$ROOT/core/target/release/examples/list_bench"

if [[ ! -d "$DIR" ]]; then
  "$BENCH" gen "$DIR" "$COUNT" >/dev/null
fi

OUT="$("$BENCH" run "$DIR" 9)"
print -r -- "$OUT"

MEDIAN="$(print -r -- "$OUT" | awk '/^Bulk:/ { for (i = 1; i <= NF; i++) if ($i == "total") print $(i + 1) }')"
if [[ -z "$MEDIAN" ]]; then
  echo "could not read the bulk median" >&2
  exit 2
fi
if (( MEDIAN > BUDGET_MS )); then
  print -P "%F{red}✗ ${MEDIAN} ms is over the ${BUDGET_MS} ms budget%f"
  exit 1
fi
print -P "%F{green}✓ ${MEDIAN} ms (budget ${BUDGET_MS} ms)%f"
