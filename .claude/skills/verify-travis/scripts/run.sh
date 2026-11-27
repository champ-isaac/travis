#!/usr/bin/env bash
# Builds travis, runs it once against $VERIFY_BASE_URL, saves evidence, and prints PASS/FAIL per flow.
# The app has no arguments: it runs all flows in one process, so this does too.
# Usage: scripts/run.sh
# Env:   VERIFY_BASE_URL (default http://127.0.0.1:8080)
#        API_KEY, else VERIFY_API_KEY, else the key in .apiKey (VERIFY_KEY_FILE), else verify-dummy: the key the app sends
#        VERIFY_EVIDENCE_DIR (default ${TMPDIR:-/tmp}/verify-travis; a timestamped subfolder is made)
# Auth:  when the base URL is the key proxy port (VERIFY_MLX_PORT, default 8099), every curl here sends
#        "Authorization: Bearer <key from .apiKey>" via -H @- (stdin), so the key is never in argv or output.
# Exit:  0 = every flow PASS, 1 = at least one FAIL, 2 = could not run.
set -u
ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BASE_URL="${VERIFY_BASE_URL:-http://127.0.0.1:8080}"
EV="${VERIFY_EVIDENCE_DIR:-${TMPDIR:-/tmp}/verify-travis}/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$EV" || exit 2
echo "evidence: $EV"

KEYF="${VERIFY_KEY_FILE:-$ROOT/.apiKey}"
KEY=""; [ -s "$KEYF" ] && KEY="$(tr -d '[:space:]' < "$KEYF")"
port="${BASE_URL##*:}"; port="${port%%/*}"
SEND_KEY=""; [ "$port" = "${VERIFY_MLX_PORT:-8099}" ] && SEND_KEY=1
if [ -n "$SEND_KEY" ] && [ -z "$KEY" ]; then echo "port $port is the key proxy but $KEYF is missing or empty"; exit 2; fi
authed_curl() { if [ -n "$SEND_KEY" ]; then printf 'Authorization: Bearer %s\n' "$KEY" | curl -H @- "$@"; else curl "$@"; fi; }

ids="$(authed_curl -s -m 5 "$BASE_URL/v1/models" | python3 -I -c 'import sys,json; print("\n".join(m["id"] for m in json.load(sys.stdin)["data"]))' 2>/dev/null)"
[ -n "$ids" ] || { echo "no models at $BASE_URL/v1/models (a 401 means the key in $KEYF is wrong); run scripts/doctor.sh"; exit 2; }
printf '%s\n' "$ids" > "$EV/models.txt"
first="$(head -1 "$EV/models.txt")"

# Do not use -trimpath: utils.ProjectRoot() finds the repo from the compiled-in source path.
(cd "$ROOT" && go build -o "$EV/travis" ./cmd) || { echo "go build failed"; exit 2; }

# godotenv.Load fails if no .env exists, but it never overrides variables already in the
# environment. So the real .env is left alone and process env wins. If .env is missing,
# create an empty scaffold and remove it on exit.
scaffold=""
if [ ! -e "$ROOT/.env" ]; then : > "$ROOT/.env"; scaffold="$ROOT/.env"; echo "created scaffold $scaffold (removed on exit)"; fi
trap '[ -n "$scaffold" ] && rm -f "$scaffold"' EXIT

(cd "$ROOT" && BASE_URL="$BASE_URL" API_KEY="${API_KEY:-${VERIFY_API_KEY:-${KEY:-verify-dummy}}}" VERSION=v1 \
   timeout "${VERIFY_TIMEOUT:-300}" "$EV/travis" >"$EV/app.out" 2>"$EV/app.err"; echo "$?" > "$EV/exit-code")
echo "app exit code: $(cat "$EV/exit-code") (the app exits 0 even on errors, so the flows below are the real result)"

rc=0
flow() { # name, condition-result(0/1), detail
  if [ "$2" = 0 ]; then printf 'PASS  %-8s %s\n' "$1" "$3"; else printf 'FAIL  %-8s %s\n' "$1" "$3"; rc=1; fi
}
E="$EV/app.err"
grep -qE 'panic:|no such file|connection refused|no models loaded|invalid memory' "$E"; crashed=$?
flow startup $((crashed==0)) "no panic, missing .env, refused connection or empty model list"
sed -n 1p "$E" | grep -qF "$first"
flow models $? "first log line is the first id from /v1/models: $first"
grep -qi 'taipei' "$E" && grep -qE 'input tokens: +[1-9]' "$E"
flow qa $? "reply to the capital question mentions Taipei and token usage is logged"
grep -qE 'tool call: +\[\{' "$E"
flow toolcall $? "the calculator question produced a parsed tool call (tool call: [{...}])"
# The model sometimes multiplies by itself, so the answer alone proves nothing. The app logs
# "calling calculator with args" only when it really executes the tool (internal/openai/completion.go).
grep -q 'calling calculator with args' "$E" && grep -qE '7,?006,?652' "$E"
flow toolexec $? "the calculator tool was executed by the app and the answer 7006652 (1234 x 5678) is in the log"
echo "--- app.err (first 12 lines, 200 chars each)"; cut -c1-200 "$E" | head -12
exit $rc
