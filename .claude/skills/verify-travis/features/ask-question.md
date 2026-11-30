# Ask a question

Travis sends the first fixed question, "What's the capital of Taiwan?", to the model, logs the reply, and logs how many tokens it used.

## Sub-features

- `ask-reply` logs the model's reply text.
- `ask-usage` logs `input tokens`, `output tokens` and `reasoning tokens`.

## How to get to it (user POV)

- Run `go run ./cmd`. This question is the first prompt, and it is hard-coded in `cmd/main.go`.

## Driving it with scripts/run.sh

Preconditions:

- Model discovery passes (`startup` and `models` say `PASS`).

- **Run.** Run `.claude/skills/verify-travis/scripts/run.sh`. The `qa` line says `PASS`.
- **Reply.** In `<evidence>/app.err`, the line after the model id holds the reply and contains `Taipei`.
- **Usage.** The next three lines read `input tokens:  N`, `output tokens:  N` and `reasoning tokens:  N`, with N above 0 for input and output.

## Gotchas

- The reply starts with raw control tokens such as `<|message_model|><|content_thinking|>`. The server returns them as text, and the app does not strip them. That is current behaviour, not a bug in your change.
- `reasoning tokens` is 0 even though the model reasons. Both servers tried here report no reasoning tokens.
- The first input token count is large (about 200 with `mlx_lm.server`) because the calculator schema is sent with the prompt. The count depends on the server's chat template.
- Wording varies from run to run at temperature 0.7. Assert on `Taipei` and the token lines only.
