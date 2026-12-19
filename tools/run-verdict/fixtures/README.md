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

## claude-code-action execution files (Agent SDK 0.3.353, 2026-12-19)

`anthropics/claude-code-action` (main, read 2026-12-19) collects every Agent SDK message and writes them as one JSON array (`JSON.stringify(messages, null, 2)`) to `$RUNNER_TEMP/claude-execution-output.json`, its `execution_file` output. It sets `conclusion: success` when the result has `subtype: success` and `is_error: false`, without looking at `permission_denials`. These two files were made the same way with the same SDK version the action pins (`@anthropic-ai/claude-agent-sdk` 0.3.353), outside GitHub Actions, in a fresh temp folder, `maxTurns: 4`:

| File | Run | The action's rule would say |
|------|-----|-----------------------------|
| action-execution-ok.json | Write allowed (`allowedTools: Read, Write`) | success |
| action-execution-denied.json | Write not allowed (`allowedTools: Read`): 1 refusal | **success** |

Trimmed for privacy: the `system/init` message keeps only `type`, `subtype`, `claude_code_version`, `permissionMode`, `model`, `cwd` and `tools` (the rest listed the sandbox's plugins, skills and MCP servers), and `active_goal`, `autocompact_state`, `rate_limit_event` and `thinking_tokens` messages plus session ids were dropped. The checker only reads the result and `permission_denied` messages, which are untouched.
