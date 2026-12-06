---
name: verify-travis
description: Drive the Travis CLI end to end against a local OpenAI-compatible model server (mlx_lm.server) and prove its flows from the log. Use when you need to check a change to cmd/, internal/openai, external/ or the tool schemas without reading the code.
---

# Verify Travis

Travis is a Go command-line program (`go run ./cmd`). It has no flags and no interactive input. One run does this, in order, and prints everything through Go's `log` package to **stderr**:

1. Reads `.env`, connects to the model server at `BASE_URL`, and takes the **first** model from `/v1/models`.
2. Asks "What's the capital of Taiwan?" with the `basic_calculator` tool offered.
3. Asks "What's is 1234 x 5678" with the same tool, and runs the calculator if the reply contains a tool call.

Each step logs the reply, any tool call, and input, output and reasoning token counts. The feature map is in [features/README.md](features/README.md). Read it, then the feature file for what you changed.

## Launch

There is nothing to start for Travis itself. The run script builds it and runs it once. What must be running is a model server. Pick one:

- **The user's `mlx_lm.server` on `http://127.0.0.1:8080` (default).** This is the app's target (`.env` and the client default both point at it). It is the user's instance: never start, stop or restart it. Travis only sends two stateless chat requests and changes no settings. If nothing listens on 8080, the doctor fails; ask the user to start it, or use the fallback.
- **Isolated, keyed `mlx_lm.server` (fallback).** Needs `~/mlx/.venv` and `~/mlx/models/Inkling-2-Mini-4bit` from `install_mlx_inkling2.sh`, Go on the PATH, and a key in `.apiKey` in the repo root (git-ignored; create it with `(umask 077; openssl rand -hex 32 > .apiKey)`). About 17 GB of memory. `mlx_lm.server` has no auth flag, so `serve-mlx.sh start` runs two processes on loopback. The `mlx_lm.server` backend listens on 8098 with no auth. The key-checking proxy `cmd/mlx-keyproxy` listens on 8099, reads the key from `.apiKey`, answers 401 to any request without `Authorization: Bearer <key>`, and forwards the rest to 8098. Use 8099 and 8098, never 8080. `start` prints only the last 4 characters of the key:

```
.claude/skills/verify-travis/scripts/serve-mlx.sh start      # ready only after a real completion works
export VERIFY_BASE_URL=http://127.0.0.1:8099
```

Everything below reads `VERIFY_BASE_URL` (default `http://127.0.0.1:8080`). The scripts set `BASE_URL`, `API_KEY` (the key from `.apiKey` unless `API_KEY` or `VERIFY_API_KEY` is already set) and `VERSION=v1` in the app's process environment. When the base URL is the proxy port, `run.sh` and `doctor.sh` send the key as a Bearer header through `curl -H @-` (stdin), so it never appears in argv or output. `godotenv` never overrides variables already set, so the user's real `.env` is not modified and its `BASE_URL` is ignored for these runs, which lets you point at the fallback on :8099. If `.env` does not exist, `run.sh` creates an empty one and removes it when it exits.

## Doctor

Run this first, and again whenever a result looks wrong. It changes nothing.

```
.claude/skills/verify-travis/scripts/doctor.sh
```

It checks: Go is installed; this is the travis module; `.env` and `basic_calculator.json` are not shadowed by a stray file (the app keeps the **last** file in a whole-repo walk whose name starts with the wanted name); the backend answers `/v1/models`; which model is first (the one the app will use, and a failure if it looks like an embedding model); and which process owns the port. Exit 0 means worth driving.

## Drive

```
.claude/skills/verify-travis/scripts/run.sh
```

It builds `./cmd` into the evidence folder (without `-trimpath`, which would break the app's project-root lookup), runs it once, and prints one line per flow. Exit 0 means every flow passed, 1 means at least one failed, 2 means it could not run.

| Flow | Pass condition (from the log) |
|---|---|
| `startup` | no panic, missing `.env`, refused connection, or empty model list |
| `models` | the first log line equals the first id in `/v1/models` |
| `qa` | the capital reply mentions Taipei and `input tokens` is above 0 |
| `toolcall` | the log shows `tool call:  [{` with at least one parsed call |
| `toolexec` | the log shows `calling calculator with args` and the answer 7006652 |

**Known result today:** `toolcall` and `toolexec` FAIL on both backends. The model writes its calculator call as raw control tokens (`<|content_invoke_tool_json|>{"name":"calculator",...}`) inside the reply text, and the server returns no `tool_calls`, so the app logs `tool call:  []`. This is the problem described in `docs/architecture.md` (build step 2, the Inkling decoder). Do not weaken the check. When the decoder lands, these two flows should turn PASS.

To drive a single changed behaviour by hand, edit nothing in the repo. Run `scripts/run.sh` and read `app.err` in the evidence folder.

## Evidence

Each run writes `<evidence>/<UTC timestamp>/` with:

- `app.err`: the app's whole log, which is its real output
- `app.out`: stdout, normally empty
- `exit-code`: the app's exit code, which is **0 even when it failed**, so never use it as the result
- `models.txt`: the ids the server listed
- `travis`: the binary that was run

The default evidence root is `${TMPDIR:-/tmp}/verify-travis`. Set `VERIFY_EVIDENCE_DIR` to put it elsewhere. Keep it outside the repo: the app's file lookup walks the entire repository tree.

Proof standard: the flows run the real program against a real model server, so no mock is involved. A flow is proven by the pass line **and** the matching line in `app.err`. For the tool flow, the proof is the app's own `calling calculator with args` line. The right answer alone is not proof, because the model sometimes multiplies by itself at temperature 0.7. Replies are not deterministic. Assert on the facts in the table, not on exact wording.

## Cleanup

Remove only what this run started. Evidence stays.

```
.claude/skills/verify-travis/scripts/serve-mlx.sh stop      # stops the proxy and mlx_lm.server, only the pids it recorded, only if they are still ours on :8099 and :8098
```

Do nothing to the user's server on :8080. Never kill a process by name. `run.sh` already removes the scaffold `.env` it may have created.

## Helpers

| Script | Use |
|---|---|
| `scripts/doctor.sh` | read-only health check, see Doctor |
| `scripts/run.sh` | build, run, check, save evidence, see Drive |
| `scripts/serve-mlx.sh start\|stop\|status` | isolated `mlx_lm.server` behind `cmd/mlx-keyproxy`: proxy on `VERIFY_MLX_PORT` (default 8099), server on `VERIFY_MLX_BACKEND_PORT` (default 8098), key file `VERIFY_KEY_FILE` (default `.apiKey`), model `VERIFY_MLX_MODEL`, state in `VERIFY_STATE_DIR` |

## Not verified here

- The PASS path of `toolcall` and `toolexec`. No server tried here returns a populated `tool_calls`. The `toolcall` pattern was checked only against a synthetic log line.
- `AskStreaming`, web search and `AskCompletion` on its own. The app does not call them. See the feature map.
- Any cloud model. The app does not call one yet.
