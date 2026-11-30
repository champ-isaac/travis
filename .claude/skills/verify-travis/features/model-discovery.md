# Model discovery and startup

When Travis starts, it loads its settings from `.env`, connects to the model server, and uses the first model the server lists. It logs that model's id as the first line, and stops with a log message if anything is wrong.

## Sub-features

- `disc-model` logs the first model id from `/v1/models` as its first line.
- `disc-env` reads `BASE_URL`, `API_KEY` and `VERSION` from the environment or `.env`.
- `disc-fail` stops with one log line when the settings or server are wrong.

## How to get to it (user POV)

- Run `go run ./cmd` from the repo root. There are no flags and no prompt.

## Driving it with scripts/run.sh

Preconditions:

- `scripts/doctor.sh` exits 0.

- **Normal start.** Run `.claude/skills/verify-travis/scripts/run.sh`. The `startup` and `models` lines say `PASS`, and the first line of `<evidence>/app.err` is the first id in `<evidence>/models.txt`.
- **Wrong server.** Run `VERIFY_BASE_URL=http://127.0.0.1:9 .claude/skills/verify-travis/scripts/run.sh`. It exits 2 with `no models at ...` before the app starts. To see the app's own failure, run the built binary by hand with that `BASE_URL` and read stderr for `connection refused`.

## Gotchas

- The app takes the first id only. If a server lists an embedding model first, the chat call fails. `doctor.sh` fails on an id containing `embed`.
- `VERSION` must be `v1`. If it is empty, the request path loses `/v1`.
- `API_KEY` must be non-empty. An empty key makes the client constructor return nil, and the app then panics with a nil pointer. Local servers ignore the value, so the scripts send `verify-dummy`.
- The app exits with code 0 on every error. Do not use the exit code.
- `.env` sets `BASE_URL` to `http://localhost:8080`. With no server on 8080, `go test ./...` fails in `cmd` `TestCalculator` and the app logs `connection refused`.
- The app finds `.env` and `basic_calculator.json` by walking the whole repo and keeping the last file whose name starts with that name. A stray `.env.local` or `.env.bak` silently wins. Keep evidence and scratch files outside the repo.
- A built binary finds the repo through the source path compiled into it, so build inside the checkout and without `-trimpath`.
