# Calculator tool

Travis offers the model a `calculator` tool (add, subtract, multiply, divide). When the model asks to use it, Travis runs the calculation and sends the result back so the model can give a final answer. The second fixed question, "What's is 1234 x 5678", exercises this.

## Sub-features

- `calc-call` parses the model's tool call from the reply and logs it as `tool call:`.
- `calc-exec` runs the calculation and logs `calling calculator with args`.
- `calc-answer` logs a final reply containing 7006652.

## How to get to it (user POV)

- Run `go run ./cmd`. This is the second prompt, and the tool is `basic_calculator` from `schemas/basic_calculator.json`.

## Driving it with scripts/run.sh

Preconditions:

- Model discovery and `qa` pass.
- The server's chat template supports tools. Both servers tried here accept the tool list.

- **Run.** Run `.claude/skills/verify-travis/scripts/run.sh`. Read the `toolcall` and `toolexec` lines.
- **Tool call.** `toolcall` passes when `<evidence>/app.err` has a line like `tool call:  [{...}]` with at least one entry.
- **Execution.** `toolexec` passes when `app.err` has `calling calculator with args` and the number 7006652 or 7,006,652 appears.

## Gotchas

- **Both flows FAIL today, on LM Studio and on `mlx_lm.server`.** The model writes `<|content_invoke_tool_json|>{"name":"calculator","args":{...}}` inside the reply text, and the server returns no `tool_calls`. The app logs `tool call:  []` and never runs the tool. Do not mark this verified. The planned fix is the Inkling decoder in `docs/architecture.md`, build step 2.
- The right answer does not prove the tool ran. The model sometimes multiplies by itself (seen in one run on LM Studio). Only `calling calculator with args` proves execution.
- Even when a tool call is parsed, the app sends the follow-up request with only the tool result and no earlier messages (the `TODO` in `internal/openai/completion.go`). The model may not understand the result, so `calc-answer` can fail while `calc-exec` passes. Report them separately.
- The tool schema names the function `calculator`, while the file is `basic_calculator.json`. Keep both names when searching logs.
