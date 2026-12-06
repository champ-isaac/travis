#!/usr/bin/env bash
# Proves the check can fail. Each case applies one edit to a COPY of the repo (never to the real
# files) and runs that copy's scripts/check.sh. "catch" cases must show the named violation as NEW.
# (A "fix" mode also exists: no NEW violation and the named property reported FIXED. No case uses it now.)
# Usage: scripts/mutants.sh      Exit: 0 = every case behaved as expected, 1 = a case did not.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
REL="${HERE#"$ROOT"/}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
rc=0

try() { # name, expect(catch|fix), signature prefix that must show up (e.g. P3, or "P1 | empty-choices"), file, old, new
  local name="$1" expect="$2" prop="$3" file="$4" old="$5" new="$6" dir="$tmp/$1"
  mkdir -p "$dir" && rsync -a --exclude .git "$ROOT/" "$dir/"
  if ! OLD="$old" NEW="$new" F="$dir/$file" python3 -I -c '
import os,sys
s=open(os.environ["F"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit("mutation text not found exactly once in "+os.environ["F"]+": the skill is out of date with the code")
open(os.environ["F"],"w").write(s.replace(o,os.environ["NEW"]))'; then echo "ERROR  $name: could not apply"; rc=1; return; fi
  out="$("$dir/$REL/scripts/check.sh" 2>&1)"; code=$?
  case "$expect" in
    catch) if [ "$code" = 1 ] && grep -q "^  $prop" <<<"$out"; then echo "CAUGHT $name  (shows $prop: $(grep -m1 "^  $prop" <<<"$out" | sed 's/^ *//'))"; else echo "MISSED $name (exit $code)"; echo "$out" | tail -5 | sed 's/^/         /'; rc=1; fi;;
    fix)   if [ "$code" = 1 ] && ! grep -q '^NEW violations' <<<"$out" && grep -q "^  $prop" <<<"$out"; then echo "FIXED  $name  (reports $prop as FIXED, nothing new)"; else echo "WRONG  $name (exit $code)"; echo "$out" | tail -6 | sed 's/^/         /'; rc=1; fi;;
  esac
}

CMP=internal/openai/completion.go
try drop-first-call-check catch P1 $CMP $'\tresp, err := c.AskCompletion(ctx, model, tools, prompts...)\n\tif err != nil {\n\t\treturn nil, err\n\t}\n' $'\tresp, _ := c.AskCompletion(ctx, model, tools, prompts...)\n'
try drop-calculator-error-check catch P4 $CMP $'\t\t\tresult, err := external.Calculator(ctx, args)\n\t\t\tif err != nil {\n\t\t\t\treturn nil, err\n\t\t\t}\n' $'\t\t\tresult, _ := external.Calculator(ctx, args)\n'
try drop-followup-check catch P3 $CMP $'\t\t\t})\n\t\t\tif err != nil {\n\t\t\t\treturn nil, err\n\t\t\t}\n' $'\t\t\t})\n'
try calculator-accepts-any-operator catch P4 external/calculator.go $'\t\treturn 0, fmt.Errorf("unknown operator: %s", args.Operator)' $'\t\t_ = fmt.Sprint(args.Operator)\n\t\treturn 0, nil'
try drop-empty-choices-guard catch "P1 | empty-choices" $CMP $'\tif len(resp.Choices) == 0 {\n\t\treturn nil, fmt.Errorf("server returned no choices for model %q", model)\n\t}\n' ''
try drop-finite-check catch P5 external/calculator.go $'\tif math.IsInf(result, 0) || math.IsNaN(result) {\n\t\treturn 0, fmt.Errorf("%s of %v and %v is not a finite number", args.Operator, args.FirstNumber, args.SecondNumber)\n\t}\n' $'\t_ = math.Pi // mutated: check removed, import kept\n'
exit $rc
