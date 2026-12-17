# Fixtures: real `claude -p` outputs, Claude Code 2.1.349, 2026-12-16

Paths rewritten to /tmp/proj. Each run was in a fresh, never-trusted git folder, `--max-turns 4` unless noted, stdin from /dev/null.

| File | Run | claude exit code |
|------|-----|------------------|
| ok.json | Write allowed via `--allowedTools Write` | 0 |
| denied.json | Write, no allow rule | 0 (subtype success) |
| denied.stream.jsonl | same, `--output-format stream-json --verbose` | 0 |
| killed.stream.jsonl | denied.stream.jsonl with its result line removed (simulated kill) | n/a |
| maxturns.json | Write allowed, `--max-turns 1` | 1 |
| denyread.json | Read of a file denied by `--settings` deny rule | 0 |
| dontask.json | Write, `--permission-mode dontAsk` | 0 |
| hook-block.json | Write allowed, PreToolUse hook exits 2 | 0 |
| bash-denied.stream.jsonl | Bash `touch`, no allow rule, stream-json | 0 |
| trust-warning.stderr.txt | stderr of an untrusted run with 4 project allow rules | 0 |
