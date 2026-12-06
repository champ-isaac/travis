#!/usr/bin/env bash
# Runs the exhaustive check on the real code and compares its violations with baseline.txt.
# Usage: scripts/check.sh [--accept]    (--accept rewrites baseline.txt to what the code does now)
# Exit:  0 = violations equal the baseline, 1 = they differ (NEW or FIXED), 2 = the check could not run.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
REL="${HERE#"$ROOT"/}"
export LC_ALL=C
out="$(mktemp)"; trap 'rm -f "$out"' EXIT

(cd "$ROOT" && go test -count=1 -v "./$REL/check" >"$out" 2>&1)
if ! grep -q '^EXPLORED .* scenarios' "$out" || ! grep -q '^EXPLORED .* calculator inputs' "$out"; then
  echo "the check did not run (compile error or missing module?). Last lines:"; tail -20 "$out"; exit 2
fi
beyond="$(sed -n 's/^EXPLORED [0-9]* scenarios, \([0-9]*\) needed.*/\1/p' "$out")"
if [ "$beyond" != 0 ]; then
  echo "BOUND TOO SMALL: $beyond scenarios need more requests than maxDepth in check/enumerate_test.go. The result does not cover AgentTask."; exit 2
fi
grep '^EXPLORED ' "$out"

sed -n 's/^VIOLATION \(.*\) :: .*/\1/p' "$out" | sort -u > "$out.now"
sort -u "$HERE/baseline.txt" > "$out.base"
if [ "${1:-}" = "--accept" ]; then cp "$out.now" "$HERE/baseline.txt"; echo "baseline.txt rewritten ($(wc -l < "$out.now" | tr -d ' ') violations)"; rm -f "$out.now" "$out.base"; exit 0; fi

new="$(comm -13 "$out.base" "$out.now")"; fixed="$(comm -23 "$out.base" "$out.now")"; rm -f "$out.now" "$out.base"
rc=0
if [ -n "$new" ]; then rc=1; echo "NEW violations (a property the baseline does not know about is broken):"; echo "$new" | sed 's/^/  /'
  echo "details:"; grep '^VIOLATION ' "$out" | grep -F -f <(echo "$new" | sed 's/^/VIOLATION /') | cut -c1-240 | sed 's/^/  /'; fi
if [ -n "$fixed" ]; then rc=1; echo "FIXED (in baseline.txt, no longer violated; confirm, then run scripts/check.sh --accept):"; echo "$fixed" | sed 's/^/  /'; fi
[ "$rc" = 0 ] && echo "same violations as baseline.txt ($(grep -c . "$HERE/baseline.txt") known findings, see SKILL.md)"
exit $rc
