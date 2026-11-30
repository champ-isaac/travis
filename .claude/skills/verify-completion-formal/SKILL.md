---
name: verify-completion-formal
description: Exhaustively checks Travis's chat-completion path (AgentTask, AskCompletion and the calculator in internal/openai/completion.go and external/calculator.go) for panics and swallowed errors, for every sequence of server answers up to the most requests it can make. Use before and after any change to internal/openai/completion.go, internal/openai/client.go, external/calculator.go, or how cmd/main.go reads the reply.
---

# Verify the completion path (formal)

`AgentTask` sends the user's question to the model server, runs the calculator if the model asks for it, sends the result back, and returns the final reply. `cmd/main.go` then reads `resp.Choices[0]` straight after `err == nil`. This skill checks that **whatever the server answers, `AgentTask` either returns a usable reply or returns an error, and never panics.** It runs the real code. It does not model it.

## What is checked

| ID | Property (plain) | Harm if broken | Code |
|---|---|---|---|
| P1 | `AgentTask` never panics, whatever the server answers. | The CLI crashes with a stack trace instead of printing an error. | `AgentTask` in `internal/openai/completion.go` |
| P2 | If `AgentTask` returns no error, the reply has at least one choice. | `cmd/main.go` reads `resp.Choices[0]` and panics. | `AgentTask`, `AskCompletion`; reader at `cmd/main.go` |
| P3 | A chat call that failed (HTTP error or unreadable body) is never reported as success. | A broken server looks like a good answer. | `AskCompletion`, both calls inside `AgentTask` |
| P4 | A calculator call the app must refuse (unknown operator, arguments that are not JSON) is never reported as success. | The model gets a made-up "0" as the tool result. | calculator branch of `AgentTask`; `Calculator` in `external/calculator.go` |
| P5 | When `Calculator` succeeds, the number is finite (not `+Inf`, `-Inf` or `NaN`). | The model is told the answer is `+Inf` or `NaN`, and nothing flagged it. | `Calculator` in `external/calculator.go` |

## Tool, and why

No Go program verifier is practical to install and run in this repo. So the check calls the **real** `AgentTask` against a local scripted server (`net/http/httptest`) and tries every sequence of server answers, depth first, in `check/enumerate_test.go`. Nothing is a hand model of the function, so the check cannot drift from what the code does. The only thing modelled is the server, as a list of ten answers.

It is not TLA+, so `/statechart` does not apply.

## What "every case" means

One `AgentTask` call makes 1 request, plus 1 more for each calculator call in the first answer. The largest first answer here has two calculator calls, so the most it can make is 3 requests. The check tries every sequence of answers for each request it makes, and **fails if any scenario needs more than 3**, so the bound cannot hide a case. Today that is 100 scenarios.

| Server answer | What it stands for |
|---|---|
| `http-500` | the server errors (status 500, JSON error body) |
| `bad-json` | HTTP 200 with a body that is cut off |
| `empty-choices` | HTTP 200 with `"choices": []` |
| `reply` | a normal text answer |
| `calc-ok` | the model asks for the calculator once, with valid arguments |
| `calc-two-ok` | two valid calculator calls in one answer |
| `calc-ok-badop` | a valid call, then a call with an operator that does not exist |
| `calc-badop` | one call with an operator that does not exist |
| `calc-badargs` | one call whose arguments are not JSON |
| `unknown-tool` | the model asks for a tool Travis does not have |

Fixed on purpose: the prompt (`"hi"`), the tool list (`basic_calculator`, read from `schemas/basic_calculator.json`), retries off. `Calculator` is tried on 6 operators (the 4 real ones, `power`, empty) times 7 values each side, including `1e308`, `MaxFloat64` and `0`.

## Run

```
.claude/skills/verify-completion-formal/scripts/check.sh
```

About 5 seconds. It needs Go and nothing else: no model server, no network. It compares the violations it finds with `baseline.txt` and exits `0` if they are the same, `1` if they differ, `2` if it could not run.

- `NEW violations` means a property the baseline does not know about is broken. This is a real bug in your change until you prove otherwise.
- `FIXED` means a known finding no longer happens. Confirm it, then run `scripts/check.sh --accept` and update the findings below.
- `BOUND TOO SMALL` means a change made `AgentTask` send more than 3 requests. Raise `maxDepth` in `check/enumerate_test.go` and run again.

The check lives in a dot directory, so `go test ./...` and the linters skip it. Run it by the script or by `go test -v ./.claude/skills/verify-completion-formal/check`.

## Real bug or modelling error?

Each `VIOLATION` line reads `P<n> | <answer 1> > <answer 2> ... :: <what happened>`. The part before `::` is the exact sequence of server answers. Replay it by hand: serve those answers in that order from a local server and call `AgentTask`.

- If the code really does that, it is a bug. Report it with the sequence. Do not weaken the property or remove the answer from the list to make it pass.
- If the code is right and the check is wrong, the check is out of date with an intended change (for example, `AgentTask` now loops until the model stops calling tools). Then follow "When a change is intended".

## Findings today (the baseline)

`baseline.txt` is empty: both findings are fixed and the check reports no violation. The code is the working tree at the sync commit below.

**F1. An empty `choices` list is not handled: FIXED 2026-11-27.** Before the fix, a server answer of HTTP 200 with `"choices": []` made `AgentTask` panic at `message := resp.Choices[0].Message` (first answer), or return success with no choices so that `cmd/main.go` panicked on `resp.Choices[0]` (follow-up answer). That was 10 signatures (`P1 | empty-choices` and nine `P2 | ... > empty-choices`). `AskCompletion` now ends with `if len(resp.Choices) == 0 { return nil, fmt.Errorf("server returned no choices for model %q", model) }`, and the check reports all ten as `FIXED`. I have not seen `mlx_lm.server` send an empty `choices` list, so the fix is protection, not a response to a seen failure.

**F2. The calculator can return a non-finite number with no error: FIXED 2026-11-27.** Before the fix, `0 divide 0` returned `NaN` and `1e308 add 1e308` returned `+Inf`, and `AgentTask` would have sent that text back to the model (it formats the number with `strconv.FormatFloat`; read from the code, not run). That was 4 signatures (`P5 | calculator:add`, `subtract`, `multiply`, `divide`). `Calculator` now computes the result and, after the `switch`, returns `fmt.Errorf("%s of %v and %v is not a finite number", ...)` for `+Inf`, `-Inf` and `NaN`. The check reports all four as `FIXED`. No calculator unit test exists in `external/`; this check is the only test that exercises it.

Not part of any property, seen while reading and **not checked here**: the follow-up request carries only the tool message (no original question, no assistant tool call, no `tool_call_id`); tool calls in the follow-up answer are not executed; an `unknown-tool` call is silently ignored.

## Keeping it in step with the code

| File | Covered because |
|---|---|
| `internal/openai/completion.go` | `AgentTask`, `AskCompletion`, `LoadExternToolSchemas`, `ofCompletion` |
| `internal/openai/client.go` | `New` and its options build the client the check uses |
| `external/calculator.go` | `Calculator`, `CalcArgs` |
| `models/models.go` | `Prompt`, `Role` |
| `pkg/utils/utils.go` | `LoadExternToolSchemas` finds the tool schema through it |
| `schemas/basic_calculator.json` | the tool schema sent with every request |
| `cmd/main.go` | the reader of `resp.Choices[0]` that P2 protects |

**Sync commit:** `a2dbe6d` (branch `feature/github-ci-workflow`) **plus uncommitted edits** to `internal/openai/completion.go` (the F1 guard at the end of `AskCompletion`), `internal/openai/client.go` (an empty API key is accepted instead of returning nil) and `external/calculator.go` (the F2 finite-result check). The exact files are pinned by `covered.txt`: each line is the `git hash-object` of the working-tree file when the check was last confirmed to describe it. Last confirmed 2026-11-27, with `check.sh` reporting the same 0 violations as the empty `baseline.txt`.

Before trusting a pass, run:

```
.claude/skills/verify-completion-formal/scripts/sync-status.sh
```

It prints `CHANGED <file>` for any covered file that differs from `covered.txt`. If one did, reread that file's functions against the table at the top and the answers list, run `scripts/check.sh` and `scripts/mutants.sh`, and only then run `scripts/sync-status.sh --record` and move **Sync commit** forward. Do not move it without confirming the check still describes the code at the new commit.

## Proof that the check can fail

```
.claude/skills/verify-completion-formal/scripts/mutants.sh
```

About 15 seconds. It applies each edit to a **copy** of the repo (the real files are never touched) and requires the check to see it:

| Edit in the copy | Must show |
|---|---|
| drop the error check after the first `AskCompletion` | P1 |
| drop the error check after `Calculator` | P4 |
| drop the error check after the follow-up `AskCompletion` | P3 |
| make `Calculator` accept any operator | P4 |
| `drop-empty-choices-guard`: remove the `len(resp.Choices) == 0` guard at the end of `AskCompletion` | `P1 \| empty-choices` as a NEW violation (the F1 panic returns) |
| `drop-finite-check`: remove the finite-result check in `Calculator` (`external/calculator.go`) | P5 (the F2 non-finite result returns) |

Last run 2026-11-27: all six cases `CAUGHT`, each by its own property, and the script exits 0. If one prints `MISSED`, `WRONG` or `could not apply`, the check or its edits no longer match the code; fix the skill, not the copy.

The unmarshal check (`failed to unmarshal calculator args`) has no edit here: removing it changes nothing the check can see, because the calculator then refuses the empty operator anyway.

## When a change is intended

If a change to the covered files is meant to alter the path (for example a new tool, a loop until the model stops calling tools, a different retry setting), update the check first: add or change the server answers in `behaviors`, raise `maxDepth` if needed, add a row to the property table, add an edit to `scripts/mutants.sh` that the new check must catch, then `scripts/check.sh`, `scripts/mutants.sh`, `scripts/check.sh --accept`, `scripts/sync-status.sh --record`.

## Not covered

- A real `mlx_lm.server`. The server here is scripted, so the check says nothing about what a real server sends, only about what `AgentTask` does with each answer.
- Streaming (`AskStreaming`, `/v1/responses`), web search, and `ListModels`. Nothing in `cmd/` calls them for chat.
- Whether the model's answer is right, the wire format of Inkling's raw control tokens (build step 2 in `docs/architecture.md`), and prompt content.
- Timeouts and cancellation: the context is never cancelled and retries are off.
- More than 3 requests per call, other tools, or calculator inputs beyond the 7 values listed.
- Data races. The check is sequential.
