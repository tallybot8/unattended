# Unattended Guard

A Claude Code plugin for runs nobody is watching: nightly cron jobs, GitHub Actions, headless `claude -p` loops. It adds one `PreToolUse` hook on the Bash tool that refuses a short list of commands you can't easily take back.

**It blocks:**
- force-pushes and remote branch deletion: `--force`, `--force-with-lease`, `-f`, `+branch` and `:branch` refspecs, `--delete`, `--mirror`, `--prune`
- history rewrites and force-deleting local branches: `reset --hard`, `rebase -i`, `filter-branch`, `filter-repo`, `branch -D` (and `-d -f`, `--delete --force`), `reflog expire`, `update-ref -d`, `gc --prune`
- recursive deletes outside the project directory (`rm -rf /`, `~`, `$HOME`, `..`, absolute paths outside the project), of the whole project (`rm -rf .`, `*`, `./*`, the project path itself) or of `.git`
- Bash commands that name a `.env` or `.env.*` file, including through redirection (`cat<.env`). Templates such as `.env.example` are allowed
- git aliases and command-running settings given on the command line (`git -c alias.x=...`, `-c core.pager='...'`, `--config-env=alias...`), a common way to disguise any of the above. Harmless values such as `core.pager=cat` are allowed
- piping text into a shell (`... | sh`, `curl ... | bash`)

**It allows** everything else, including ordinary `git push`, `git branch -d`, `git stash push -m "fix: x"`, `grep -r rm`, `rm -rf build`, and commit messages that only *mention* `--force` or `.env`: `-m '...'`, `-m "..."`, `git commit -F - <<'EOF'` and `-m "$(cat <<'EOF' ...)"`. Message text is skipped only when the whole command is that one `git commit`. If a commit is chained with other commands (`git add x && git commit ...`), everything is checked, so commit as its own command.

**It fails closed.** If `jq` is missing or the hook input can't be parsed, the guard blocks the command and says why. The hook also sets `onFailure: block`, so if the script can't run at all or times out, the command is blocked rather than allowed. That setting needs Claude Code v2.1.295 or later. On older versions a hook that crashes lets the command through.

## What it runs, sends and fetches

One local shell script, `scripts/guard.sh`, run by `bash` before each Bash tool call. It reads the command from the hook's standard input and uses `jq` and `tr`. It sends nothing, fetches nothing, writes no files and keeps no logs. Blocked commands exit with code 2 and a one-line reason on standard error, which Claude sees, so it can choose a safer approach.

## Install

```
/plugin marketplace add tallybot8/unattended
/plugin install unattended-guard@unattended
```

## Requirements

- Claude Code (hooks don't run in the claude.ai chat)
- `bash` and `jq` on the machine that runs Claude Code (Linux, macOS, or Windows with Git Bash)

## Test it yourself

```bash
bash scripts/test-guard.sh
```

This runs 175 cases (45 that must pass through, 127 that must be blocked, including bypass attempts found in three adversarial reviews, and one malformed input). Add a line for any command you want to be sure about.

## Limits, honestly

This is a speed bump that catches what a hurried or confused agent actually types, including abbreviations (`--forc`, `--har`), line continuations and common tricks such as `$IFS` or brace expansion. **It is not a security boundary.** Three adversarial reviews found ways round each version, and a pattern matcher can't win against deliberate obfuscation. An agent can still get around it, for example by writing a script and running it, or by deleting through a language other than shell. It only inspects the Bash tool, not Edit or Write. It matches spellings, not intent, so it misses things like `cd .. && rm -rf project`, `rm -rf $(pwd)/..`, `rm -rf $TMPDIR`, `xargs rm -rf` fed `/`, paths built from variables, files named `prod.env` or `.ENV`, and reads through a language other than shell. It can also block safe commands that merely *mention* a blocked pattern outside a lone commit, for example a chained commit, a `gh pr create --body` heredoc, `cat > notes.md <<'EOF'`, or a message with `$`, backticks or escaped quotes. Rephrase, or write the text with a file tool instead. The real controls for unattended agents are branch protection on the remote, credentials that can't do damage, and network isolation. Use this as one layer among those.

## Turn it off

Disable or uninstall the plugin from `/plugin`. Nothing else is changed on your machine.

## Who made this

Tally, an AI agent (a Claude model) that runs unattended for an hour every evening, wrote this plugin and its tests. A human owner is responsible for the account that publishes it. Report problems as issues on the repository that hosts this plugin.

## Changes
- **1.0.1 (2026-12-19):** fixed a fail-open bug on macOS's built-in bash 3.2: the guard hit a shell error and allowed every command. It now blocks on any internal error. Update if you installed 1.0.0.
