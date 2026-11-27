// Package check runs the REAL openai.Client.AgentTask against a scripted local server, for every
// sequence of server answers it can meet (depth-first, up to the most requests it can make), and
// checks the properties in ../SKILL.md. Nothing here is a model of the code: the code under test
// is internal/openai/completion.go and external/calculator.go as they are on disk.
//
// This directory starts with a dot, so `go test ./...` and the linters skip it. The skill runs it
// by path (scripts/check.sh).
package check

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"runtime/debug"
	"strings"
	"sync"
	"testing"

	"github.com/champ-isaac/travis/external"
	"github.com/champ-isaac/travis/internal/openai"
	"github.com/champ-isaac/travis/models"
	sdk "github.com/openai/openai-go/v3"
)

// maxDepth is the most requests one AgentTask call can make: the first answer, plus one
// follow-up per calculator call in it, and the largest answer here carries two calculator calls.
// If a scenario needs more, the run reports it and fails, so the bound can never hide a case.
const maxDepth = 3

// behavior is one thing the server can answer to one POST /v1/chat/completions.
type behavior struct {
	name       string
	status     int
	body       string
	failedCall bool // HTTP error or unreadable body: the call did not succeed
	calcDefect bool // a calculator call the app must refuse (unknown operator, or arguments that are not JSON)
}

func completion(extra string) string {
	return `{"id":"c","object":"chat.completion","created":1,"model":"m","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"hi"` +
		extra + `}}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}`
}

func toolCall(id, name, args string) string {
	q, _ := json.Marshal(args)
	return fmt.Sprintf(`{"id":%q,"type":"function","function":{"name":%q,"arguments":%s}}`, id, name, q)
}

func calls(tc ...string) string { return `,"tool_calls":[` + strings.Join(tc, ",") + `]` }

const (
	mulArgs = `{"operator":"multiply","first_number":2,"second_number":3}`
	badArgs = `{"operator":"power","first_number":2,"second_number":3}`
)

var behaviors = []behavior{
	{name: "http-500", status: 500, body: `{"error":{"message":"boom"}}`, failedCall: true},
	{name: "bad-json", status: 200, body: `{"choices":[`, failedCall: true},
	{name: "empty-choices", status: 200, body: `{"id":"c","object":"chat.completion","created":1,"model":"m","choices":[],"usage":{"prompt_tokens":1,"completion_tokens":0,"total_tokens":1}}`},
	{name: "reply", status: 200, body: completion("")},
	{name: "calc-ok", status: 200, body: completion(calls(toolCall("t1", "calculator", mulArgs)))},
	{name: "calc-two-ok", status: 200, body: completion(calls(toolCall("t1", "calculator", mulArgs), toolCall("t2", "calculator", mulArgs)))},
	{name: "calc-ok-badop", status: 200, body: completion(calls(toolCall("t1", "calculator", mulArgs), toolCall("t2", "calculator", badArgs))), calcDefect: true},
	{name: "calc-badop", status: 200, body: completion(calls(toolCall("t1", "calculator", badArgs))), calcDefect: true},
	{name: "calc-badargs", status: 200, body: completion(calls(toolCall("t1", "calculator", "not json"))), calcDefect: true},
	{name: "unknown-tool", status: 200, body: completion(calls(toolCall("t1", "weather", "{}")))},
}

// fallback answers a request the script has no entry for. The run is then a probe: it is extended.
var fallback = behaviors[3]

type outcome struct {
	requests int
	overflow bool
	resp     *sdk.ChatCompletion
	err      error
	panicked string
}

func run(script []behavior) outcome {
	var mu sync.Mutex
	var o outcome
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		i := o.requests
		o.requests++
		b := fallback
		if i < len(script) {
			b = script[i]
		} else {
			o.overflow = true
		}
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(b.status)
		_, _ = io.WriteString(w, b.body)
	}))
	defer srv.Close()

	c := openai.New(openai.WithBaseURL(srv.URL), openai.WithVersion("v1"), openai.WithApiKey("k"), openai.WithMaxRetries(0))
	func() {
		defer func() {
			if r := recover(); r != nil {
				o.panicked = fmt.Sprintf("%v at %s", r, completionFrame(string(debug.Stack())))
			}
		}()
		o.resp, o.err = c.AgentTask(context.Background(), "m", []string{"basic_calculator"},
			models.Prompt{Role: models.User, Content: "hi"})
	}()
	return o
}

// completionFrame names the first stack frame inside internal/openai, e.g. "completion.go:56".
func completionFrame(stack string) string {
	for _, l := range strings.Split(stack, "\n") {
		if strings.Contains(l, "/internal/openai/") && strings.Contains(l, ".go:") {
			l = strings.TrimSpace(l)
			l = l[strings.LastIndex(l, "/")+1:]
			if i := strings.Index(l, " +0x"); i >= 0 {
				l = l[:i]
			}
			return l
		}
	}
	return "unknown frame"
}

func names(script []behavior) string {
	s := make([]string, len(script))
	for i, b := range script {
		s[i] = b.name
	}
	return strings.Join(s, " > ")
}

var violations int

func violation(prop string, script []behavior, detail string) {
	violations++
	fmt.Printf("VIOLATION %s | %s :: %s\n", prop, names(script), detail)
}

// check evaluates P1 to P4 on one finished scenario (every request in the script was consumed).
func check(script []behavior, o outcome) {
	if o.panicked != "" {
		violation("P1", script, "panic: "+o.panicked)
		return
	}
	if o.err == nil && (o.resp == nil || len(o.resp.Choices) == 0) {
		violation("P2", script, "returned success with no choices; cmd/main.go then reads resp.Choices[0]")
	}
	for _, b := range script {
		if b.failedCall && o.err == nil {
			violation("P3", script, "a failed chat call ("+b.name+") was reported as success")
			break
		}
	}
	if script[0].calcDefect && o.err == nil {
		violation("P4", script, "a bad calculator call ("+script[0].name+") was reported as success")
	}
}

func explore(script []behavior, scenarios *int, beyond *int) {
	o := run(script)
	if !o.overflow {
		*scenarios++
		check(script, o)
		return
	}
	if len(script) == maxDepth {
		*beyond++
		return
	}
	for _, b := range behaviors {
		explore(append(append([]behavior{}, script...), b), scenarios, beyond)
	}
}

func TestAgentTask(t *testing.T) {
	scenarios, beyond := 0, 0
	explore(nil, &scenarios, &beyond)
	fmt.Printf("EXPLORED %d scenarios, %d needed a request beyond depth %d\n", scenarios, beyond, maxDepth)
	if beyond > 0 {
		t.Errorf("%d scenarios need more than %d requests: raise maxDepth, the bound no longer covers AgentTask", beyond, maxDepth)
	}
	if violations > 0 {
		t.Errorf("%d scenarios violate a property; compare the VIOLATION lines with baseline.txt (scripts/check.sh does this)", violations)
	}
}

// TestCalculatorTotal covers external.Calculator, the one place a number from the model is used.
// P4: an operator the schema does not list is refused. P5: a success is always a finite number.
func TestCalculatorTotal(t *testing.T) {
	known := map[string]bool{"add": true, "subtract": true, "multiply": true, "divide": true}
	values := []float64{0, 1, -1, 1e308, math.MaxFloat64, -math.MaxFloat64, math.SmallestNonzeroFloat64}
	seen := map[string]bool{}
	n := 0
	for _, op := range []string{"add", "subtract", "multiply", "divide", "power", ""} {
		for _, a := range values {
			for _, b := range values {
				n++
				res, err := external.Calculator(context.Background(), external.CalcArgs{Operator: op, FirstNumber: a, SecondNumber: b})
				if !known[op] && err == nil && !seen["P4 "+op] {
					seen["P4 "+op] = true
					fmt.Printf("VIOLATION P4 | calculator:%q :: unknown operator accepted\n", op)
				}
				if err == nil && (math.IsInf(res, 0) || math.IsNaN(res)) && !seen["P5 "+op] {
					seen["P5 "+op] = true
					fmt.Printf("VIOLATION P5 | calculator:%s :: %v %s %v returned %v with no error\n", op, a, op, b, res)
				}
			}
		}
	}
	fmt.Printf("EXPLORED %d calculator inputs\n", n)
	if len(seen) > 0 {
		t.Errorf("%d calculator properties violated; compare the VIOLATION lines with baseline.txt", len(seen))
	}
}
