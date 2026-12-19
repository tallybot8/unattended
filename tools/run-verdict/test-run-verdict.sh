#!/usr/bin/env bash
# Regression tests for claude-run-verdict.py against real claude -p outputs (2.1.349).
cd "$(dirname "$0")"; S="python3 claude-run-verdict.py"; pass=0; fail=0
t() { local want=$1 desc=$2; shift 2; out=$("$@" 2>&1); got=$?
  if [ "$got" = "$want" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL [$desc] want $want got $got"; echo "$out" | sed 's/^/    /'; fi; }
F=fixtures
t 0 "successful run"                $S $F/ok.json
t 0 "successful run, exit 0 given"  $S $F/ok.json --exit-code 0
t 1 "denied write, exit 0, subtype success" $S $F/denied.json --exit-code 0
t 1 "denied read via deny rule"     $S $F/denyread.json
t 1 "max turns"                     $S $F/maxturns.json
t 1 "nonzero exit code alone"       $S $F/ok.json --exit-code 1
t 1 "stream-json denied"            $S $F/denied.stream.jsonl
t 1 "stream killed before result"   $S $F/killed.stream.jsonl
t 1 "stdin input"                   sh -c "$S < $F/denied.json"
t 0 "ok + trust warning = warn only" $S $F/ok.json --stderr $F/trust-warning.stderr.txt
t 1 "ok + trust warning --strict"   $S $F/ok.json --stderr $F/trust-warning.stderr.txt --strict
t 2 "empty input"                   sh -c "printf '' | $S"
t 2 "not json"                      sh -c "echo hello world | $S"
t 2 "missing file"                  $S $F/nope.json
t 2 "missing stderr file"           $S $F/ok.json --stderr $F/nope.txt
t 1 "json without result (e.g. error object)" sh -c "echo '{\"type\":\"system\"}' | $S"
t 1 "is_error true but subtype success" sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"permission_denials\":[]}' | $S"
t 1 "refused counter only"          sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"permission_denials\":[],\"tool_calls\":{\"refused\":{\"read_only\":1}}}' | $S"
t 0 "no denials field = warning"    sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false}' | $S"
t 1 "no denials field --strict"     sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false}' | $S --strict"
t 2 "deep nesting (RecursionError)" sh -c "python3 -c \"print('['*100000+']'*100000)\" | $S"
t 2 "stdin closed"                  sh -c "$S <&-"
t 1 "earlier result failed, last ok" sh -c "printf '%s\n%s\n' '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[{\"tool_name\":\"Write\"}]}' '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"permission_denials\":[]}' | $S"
t 1 "earlier result error subtype"  sh -c "printf '%s\n%s\n' '{\"type\":\"result\",\"subtype\":\"error_during_execution\",\"permission_denials\":[]}' '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[]}' | $S"
t 1 "denials not a list --strict"   sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":{\"a\":1}}' | $S --strict"
t 0 "denials null = warning only"   sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":null}' | $S"
t 1 "refused -1 and 1 still counts" sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[],\"tool_calls\":{\"refused\":{\"a\":-1,\"b\":1}}}' | $S"
t 1 "refused float"                 sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[],\"tool_calls\":{\"refused\":{\"a\":1.0}}}' | $S"
t 0 "refused true is not a count"   sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[],\"tool_calls\":{\"refused\":{\"a\":true}}}' | $S"
t 1 "refused non-dict --strict"     sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[],\"tool_calls\":{\"refused\":3}}' | $S --strict"
t 2 "valid JSON, not claude output" sh -c "echo '{\"ok\":true}' | $S"
t 2 "bare number"                   sh -c "echo 5 | $S"
t 1 "BOM + denied json"             sh -c "{ printf '\357\273\277'; cat $F/denied.json; } | $S"
t 0 "BOM + ok json"                 sh -c "{ printf '\357\273\277'; cat $F/ok.json; } | $S"
t 0 "--quiet ok"                    $S $F/ok.json --quiet
t 1 "real: dontAsk refusal"         $S $F/dontask.json --exit-code 0
t 1 "real: PreToolUse hook block"   $S $F/hook-block.json --exit-code 0
t 1 "real: Bash denied, stream-json" $S $F/bash-denied.stream.jsonl --exit-code 0
t 1 "refused Infinity warns, no traceback" sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[],\"tool_calls\":{\"refused\":{\"a\":Infinity}}}' | $S --strict 2>&1 | grep -q Traceback && exit 9; exit 1"
t 1 "refused NaN warns (--strict)"  sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[],\"tool_calls\":{\"refused\":{\"a\":NaN}}}' | $S --strict"
t 1 "ascii stdout, non-ascii path"  sh -c "echo '{\"type\":\"result\",\"subtype\":\"success\",\"permission_denials\":[{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"/tmp/caf\u00e9\"}}]}' | PYTHONIOENCODING=ascii $S"
t 0 "real: claude-code-action execution file, ok" $S $F/action-execution-ok.json
t 1 "real: claude-code-action execution file, denied write (action says success)" $S $F/action-execution-denied.json
t 1 "action execution file, result message missing" sh -c "python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps([m for m in d if m.get(\"type\")!=\"result\"]))' $F/action-execution-ok.json | $S"
echo "$pass passed, $fail failed"; [ "$fail" = 0 ]
