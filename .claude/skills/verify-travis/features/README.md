# Travis verification map

This directory is the maintained source for verifying the user-facing behaviour of Travis, a Go CLI that sends fixed prompts to an OpenAI-compatible model server. Read this index before driving the app, then use the matching feature file.

## Baseline preconditions

- A model server answers `GET $VERIFY_BASE_URL/v1/models` (default `http://127.0.0.1:8080`, the user's `mlx_lm.server`; fallback `scripts/serve-mlx.sh start`: the key-checking proxy `cmd/mlx-keyproxy` on `:8099`, forwarding to `mlx_lm.server` on `:8098`).
- The first model the server lists is a chat model, not an embedding model.
- `scripts/doctor.sh` exits 0.
- For the fallback on `:8099`, `.apiKey` exists in the repo root. The proxy answers 401 without `Authorization: Bearer <key>`. The scripts read the key from `.apiKey` and send it with `curl -H @-`, so it is never printed. The backend on `:8098` has no auth.
- The repo's `.env` is never edited. The scripts override `BASE_URL`, `API_KEY` and `VERSION` in the process environment.
- Never start, stop or restart the user's `mlx_lm.server` on `:8080`. It is only read from and sent two chat requests. Any server this run needs goes on other ports (`:8099` proxy, `:8098` server).

## Driving conventions

- Run `scripts/run.sh` from any directory. It always runs every flow, because the app has no flags.
- The result is the set of `PASS` and `FAIL` lines. The app exits 0 even on errors.
- Read the app's output in `<evidence>/app.err`. It is stderr, not stdout.
- Replies are not deterministic (temperature 0.7). Assert on facts such as a token count or a name, not exact text.

## Proof and skip reporting

- Keep `app.err`, `models.txt` and the printed flow lines for every run.
- Record which backend (`VERIFY_BASE_URL`) and which model id was used.
- Report a flow that cannot pass with the failing line and the reason. Never mark it verified through a different path.

## Features

- [Model discovery and startup](./model-discovery.md) covers reading `.env`, reaching the server and picking the model.
- [Ask a question](./ask-question.md) covers one prompt, one reply and the token counts.
- [Calculator tool](./calculator-tool.md) covers the tool call, its execution and the final answer.

## In the code but not reachable by a user

These have no entry point in the program as it stands, so they are not verified here:

- **Streaming** (`AskStreaming`). The call in `cmd/main.go` is commented out. It targets `/v1/responses`, and tool support in it is stubbed.
- **Plain completion** (`AskCompletion` called directly). Also commented out in `cmd/main.go`. It runs only inside the two questions above.
- **Web search** (`external/web_search`, Tavily and Wikipedia clients). Nothing in `cmd` or `internal` calls them. Their unit tests call the live services and need `TAVILY_TOKEN` and `TAVILY_BASEURL` in `.env`.
