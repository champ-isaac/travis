#!/usr/bin/env bash
# Tells you whether the code this skill covers has changed since the verification was last confirmed.
# Usage: scripts/sync-status.sh            (exit 0 = nothing changed, 1 = some covered file changed)
#        scripts/sync-status.sh --record   (rewrite covered.txt with today's hashes; only after you
#                                           have confirmed the check still describes the code)
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
cd "$ROOT" || exit 2
paths="$(awk 'NF && $1 !~ /^#/ {print $2}' "$HERE/covered.txt")"
if [ "${1:-}" = "--record" ]; then
  { grep '^#' "$HERE/covered.txt"; for p in $paths; do echo "$(git hash-object "$p") $p"; done; } > "$HERE/covered.txt.new" && mv "$HERE/covered.txt.new" "$HERE/covered.txt"
  echo "covered.txt rewritten at HEAD $(git rev-parse --short HEAD). Now update 'Sync commit' in SKILL.md."; exit 0
fi
rc=0
while read -r want path; do
  case "$want" in ''|\#*) continue;; esac
  have="$(git hash-object "$path" 2>/dev/null || echo missing)"
  if [ "$have" = "$want" ]; then printf 'same     %s\n' "$path"; else printf 'CHANGED  %s\n' "$path"; rc=1; fi
done < "$HERE/covered.txt"
[ "$rc" = 0 ] && echo "covered code is unchanged since the last confirmed sync" || echo "covered code changed: reread SKILL.md 'Keeping it in step' before trusting a pass"
exit $rc
