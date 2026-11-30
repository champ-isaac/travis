#!/usr/bin/env bash
# Read-only. Answers "is this checkout and backend worth driving?". Exit 0 = yes.
# Usage: scripts/doctor.sh            (backend = $VERIFY_BASE_URL, default http://127.0.0.1:8080)
set -u
ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BASE_URL="${VERIFY_BASE_URL:-http://127.0.0.1:8080}"
bad=0
# Auth: when the base URL is the key proxy port (VERIFY_MLX_PORT, default 8099), curl sends the .apiKey
# key as a Bearer header via -H @- (stdin), so the key is never in argv or in this output.
KEYF="${VERIFY_KEY_FILE:-$ROOT/.apiKey}"
KEY=""; [ -s "$KEYF" ] && KEY="$(tr -d '[:space:]' < "$KEYF")"
port="${BASE_URL##*:}"; port="${port%%/*}"
SEND_KEY=""; [ "$port" = "${VERIFY_MLX_PORT:-8099}" ] && SEND_KEY=1
authed_curl() { if [ -n "$SEND_KEY" ]; then printf 'Authorization: Bearer %s\n' "$KEY" | curl -H @- "$@"; else curl "$@"; fi; }
ok()   { printf 'ok    %s\n' "$*"; }
warn() { printf 'WARN  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; bad=1; }

command -v go >/dev/null && ok "go: $(go version)" || fail "go not on PATH"
grep -qx 'module github.com/champ-isaac/travis' "$ROOT/go.mod" 2>/dev/null \
  && ok "repo root: $ROOT (module github.com/champ-isaac/travis)" || fail "$ROOT is not the travis module"
[ -f "$ROOT/cmd/main.go" ] && ok "entry point: cmd/main.go" || fail "cmd/main.go missing"

# utils.AbsFilePath walks the whole repo and keeps the LAST file whose name starts with the
# wanted name, so a stray extra file can shadow the real one.
envs="$(cd "$ROOT" && find . -name '.env*' -not -path './.git/*' -not -path './.claude/worktrees/*' | sort | tr '\n' ' ')"
case "$envs" in
  "./.env ") ok ".env present (keys: $(sed -E 's/=.*//' "$ROOT/.env" | grep -E '^[A-Za-z_]' | tr '\n' ' '))";;
  "")        warn "no .env: run.sh will create an empty scaffold .env and remove it afterwards";;
  *)         warn "files starting with .env: $envs. The last one in walk order is the one the app loads.";;
esac
n="$(cd "$ROOT" && find . -name 'basic_calculator.json*' -not -path './.git/*' -not -path './.claude/worktrees/*' | wc -l | tr -d ' ')"
[ "$n" = 1 ] && ok "one basic_calculator.json" || warn "$n files start with basic_calculator.json; the app picks the last in walk order"

if [ -n "$SEND_KEY" ]; then
  [ -n "$KEY" ] && ok "API key read from $KEYF and sent as a Bearer header to :$port (never printed)" \
    || fail "port $port is the key proxy but $KEYF is missing or empty"
fi
if body="$(authed_curl -s -m 5 "$BASE_URL/v1/models")" && ids="$(printf '%s' "$body" | python3 -I -c 'import sys,json; print("\n".join(m["id"] for m in json.load(sys.stdin)["data"]))' 2>/dev/null)" && [ -n "$ids" ]; then
  ok "backend $BASE_URL lists: $(printf '%s' "$ids" | tr '\n' ' ')"
  first="$(printf '%s\n' "$ids" | head -1)"
  ok "the app will use the FIRST id: $first"
  case "$first" in *embed*) fail "first id looks like an embedding model; the chat call would fail";; esac
else
  fail "no model list from $BASE_URL/v1/models (start your mlx_lm.server on :8080, or scripts/serve-mlx.sh start for an isolated keyed one on :8099; a 401 means the key in $KEYF is wrong)"
fi
owner="$(lsof -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null | awk 'NR==2{print $1" pid "$2}')"
[ -n "$owner" ] && ok "port $port is owned by: $owner" || warn "nothing listens on port $port"
exit $bad
