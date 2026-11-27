#!/usr/bin/env bash
# Starts or stops an isolated mlx_lm.server for verification, behind a key-checking proxy (cmd/mlx-keyproxy).
# Use it when the mlx_lm.server on :8080 is not running (never touch the user's own server).
# mlx_lm.server has no auth flag, so: clients -> proxy on $PORT (needs "Authorization: Bearer <key>") -> mlx_lm.server on $BPORT.
# The key lives in .apiKey in the repo root (gitignored). It is never printed: only its last 4 characters are.
# Usage: scripts/serve-mlx.sh start | stop | status
# Env:   VERIFY_MLX_PORT (default 8099, the public proxy port)   VERIFY_MLX_BACKEND_PORT (default 8098, mlx_lm.server, no auth)
#        VERIFY_MLX_MODEL (default ~/mlx/models/Inkling-2-Mini-4bit)   VERIFY_KEY_FILE (default <repo>/.apiKey)
#        VERIFY_STATE_DIR (default ${TMPDIR:-/tmp}/verify-travis)
set -u
PORT="${VERIFY_MLX_PORT:-8099}"
BPORT="${VERIFY_MLX_BACKEND_PORT:-8098}"
MODEL="${VERIFY_MLX_MODEL:-$HOME/mlx/models/Inkling-2-Mini-4bit}"
PY="${VERIFY_MLX_PY:-$HOME/mlx/.venv/bin/python}"
ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
KEYF="${VERIFY_KEY_FILE:-$ROOT/.apiKey}"
STATE="${VERIFY_STATE_DIR:-${TMPDIR:-/tmp}/verify-travis}"; mkdir -p "$STATE"
MPID="$STATE/mlx-$BPORT.pid"; MLOG="$STATE/mlx-$BPORT.log"
XPID="$STATE/keyproxy-$PORT.pid"; XLOG="$STATE/keyproxy-$PORT.log"; XBIN="$STATE/mlx-keyproxy"
alive() { [ -f "$1" ] && p="$(cat "$1")" && ps -p "$p" -o command= 2>/dev/null | grep -q -- "$2"; } # pidfile, pattern: still our process?
mlx_ours()   { alive "$MPID" "mlx_lm.*--port $BPORT"; }
proxy_ours() { alive "$XPID" "mlx-keyproxy.*-listen 127.0.0.1:$PORT"; }
listening()  { lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }
authed_curl() { printf 'Authorization: Bearer %s\n' "$KEY" | curl -H @- "$@"; } # key goes through a pipe, not argv, so ps never shows it
report_key() { echo "API key auth ON. Key file: $KEYF. Key ends ...$TAIL (the full key is never printed)."; }
case "${1:-}" in
  start)
    [ -s "$KEYF" ] || { echo "missing or empty $KEYF (create it: (umask 077; openssl rand -hex 32 > $KEYF))"; exit 1; }
    KEY="$(tr -d '[:space:]' < "$KEYF")"
    [ "${#KEY}" -ge 16 ] || { echo "key in $KEYF is shorter than 16 characters"; exit 1; }
    TAIL="${KEY: -4}"
    if mlx_ours && proxy_ours; then echo "already running (mlx pid $(cat "$MPID"), proxy pid $(cat "$XPID"))"; report_key; exit 0; fi
    for pt in "$PORT" "$BPORT"; do
      { mlx_ours && [ "$pt" = "$BPORT" ]; } || { proxy_ours && [ "$pt" = "$PORT" ]; } || \
        { listening "$pt" && { echo "port $pt is in use by something else; not starting"; exit 1; }; }
    done
    [ -x "$PY" ] && [ -d "$MODEL" ] || { echo "missing $PY or $MODEL (run install_mlx_inkling2.sh)"; exit 1; }
    if ! mlx_ours; then
      nohup "$PY" -m mlx_lm server --model "$MODEL" --host 127.0.0.1 --port "$BPORT" >"$MLOG" 2>&1 &
      echo $! > "$MPID"
    fi
    for _ in $(seq 1 120); do
      curl -s -m 2 "http://127.0.0.1:$BPORT/v1/models" >/dev/null 2>&1 && break
      mlx_ours || { echo "mlx_lm.server exited early; see $MLOG"; exit 1; }
      sleep 1
    done
    (cd "$ROOT" && go build -o "$XBIN" ./cmd/mlx-keyproxy) || { echo "building cmd/mlx-keyproxy failed"; exit 1; }
    if ! proxy_ours; then
      nohup "$XBIN" -listen "127.0.0.1:$PORT" -upstream "http://127.0.0.1:$BPORT" -key-file "$KEYF" >"$XLOG" 2>&1 &
      echo $! > "$XPID"
    fi
    for _ in $(seq 1 20); do
      [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/v1/models")" = 401 ] && break
      proxy_ours || { echo "mlx-keyproxy exited early; see $XLOG"; exit 1; }
      sleep 1
    done
    # Ready means usable through the proxy with the key: list the model, then one tiny completion.
    id="$(authed_curl -s -m 5 "http://127.0.0.1:$PORT/v1/models" | python3 -I -c 'import sys,json; print(json.load(sys.stdin)["data"][0]["id"])')"
    authed_curl -s -m 120 "http://127.0.0.1:$PORT/v1/chat/completions" -H 'Content-Type: application/json' \
      -d "{\"model\":\"$id\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"max_tokens\":4,\"temperature\":0}" \
      | grep -q '"choices"' && echo "ready on :$PORT behind mlx-keyproxy (mlx_lm.server on 127.0.0.1:$BPORT, first model id: $id, pids mlx $(cat "$MPID") proxy $(cat "$XPID"), logs $MLOG $XLOG)" \
      || { echo "listening but an authenticated completion failed; see $MLOG and $XLOG"; exit 1; }
    report_key
    ;;
  stop)
    if proxy_ours; then kill "$(cat "$XPID")" && echo "stopped proxy pid $(cat "$XPID")"; rm -f "$XPID"; else echo "no proxy of ours on :$PORT (nothing killed)"; fi
    if mlx_ours; then kill "$(cat "$MPID")" && echo "stopped mlx pid $(cat "$MPID")"; rm -f "$MPID"; else echo "no mlx_lm of ours on :$BPORT (nothing killed)"; fi
    ;;
  status)
    proxy_ours && echo "proxy running pid $(cat "$XPID") on :$PORT" || echo "proxy not running"
    mlx_ours && echo "mlx_lm.server running pid $(cat "$MPID") on :$BPORT" || echo "mlx_lm.server not running"
    ;;
  *) echo "usage: $0 start|stop|status"; exit 2;;
esac
