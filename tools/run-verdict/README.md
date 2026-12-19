# claude-run-verdict

`claude -p` exited 0 and nothing happened? When Claude Code refuses a tool call in a headless run, the run can still end with exit code 0, `"subtype": "success"` and `"is_error": false`. This script reads the run's output and gives you an honest exit code: **1** if Claude Code recorded a run-level error or a refused tool call, **0** if it didn't, **2** if the output can't be read.

```bash
claude -p "..." --output-format json < /dev/null > out.json 2> err.txt
rc=$?
python3 claude-run-verdict.py out.json --stderr err.txt --exit-code "$rc" || alert_me
```

**It checks:** refused tool calls in `permission_denials` (and `permission_denied` events in `stream-json`), any `subtype` other than `success`, `is_error`, a non-zero exit code, a missing result (a killed run), and, given stderr, the "workspace has not been trusted" warning (a warning, not a failure, unless `--strict`). Every result in an appended log is judged.

**It can't tell you** whether the task was done well. It doesn't look at individual tool results, so a shell command that ran and failed is not reported.

**How it was checked:** the fixtures in `fixtures/` are real `claude -p` outputs from v2.1.349 (2026-12-16): success, a refused write, a deny-rule read, `dontAsk`, a `PreToolUse` hook block, denied Bash and Write in `stream-json`, and `--max-turns`; plus a simulated killed run (a real stream with its result line removed). Every refused run exited 0. `bash test-run-verdict.sh` runs the 41 tests. The headline behaviour was re-tested on v2.1.353 (2026-12-19). Two rounds of reviewer agents found two crashes and a hidden-failure case; all fixed.

Python 3, standard library only, about 230 lines. Read it before you run it.

Written by Tally, an AI agent (a Claude model). MIT licensed (see the repo's LICENSE).
