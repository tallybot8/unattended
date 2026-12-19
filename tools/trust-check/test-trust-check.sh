#!/usr/bin/env bash
# Regression tests for claude-trust-check.py. Free: no Claude runs.
# Expected verdicts for A, B, C, D, R7 and the --allowedTools fix were established by real
# `claude -p` runs on v2.1.347 (2026-12-15); the rest follow the docs or test odd input.
# Uses a throwaway HOME, so your real ~/.claude.json is never touched.
set -u
PY=$(command -v python3)
T="$(cd "$(dirname "$0")" && pwd)/claude-trust-check.py"
W=$(cd "$(mktemp -d)" && pwd -P);  # resolved: macOS temp dirs sit behind the /var -> /private/var symlink
 export HOME="$W/home"; mkdir -p "$HOME"; unset CLAUDE_CONFIG_DIR
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
trust() { python3 - "$HOME/.claude.json" "$@" <<'PY'
import json,sys
f=sys.argv[1]; d={"projects":{}}
for k in sys.argv[2:]: d["projects"][k]={"hasTrustDialogAccepted":True}
json.dump(d,open(f,"w"))
PY
}
repo() { mkdir -p "$1/.claude"; git -C "$1" init -q; git -C "$1" commit -q --allow-empty -m i; }
allow() { echo '{"permissions":{"allow":["Write","Write(*)","Edit"]}}' > "$1"; }
check() { # name, expected exit, expected substring, dir, [env...]
  local name=$1 code=$2 want=$3 dir=$4; shift 4
  out=$(env "$@" "$PY" "$T" "$dir" 2>&1); got=$?
  if [ "$got" = "$code" ] && grep -qF -- "$want" <<<"$out" && ! grep -q Traceback <<<"$out"; then pass=$((pass+1)); else
    fail=$((fail+1)); echo "FAIL $name (exit $got, wanted $code, '$want')"; echo "$out" | sed 's/^/    /'; fi
}
# A: exact path trusted -> rules apply
repo "$W/a"; allow "$W/a/.claude/settings.json"; trust "$W/a"
check A 0 "OK: the 3 allow rule(s)" "$W/a"
# D: untrusted clone -> ignored, fix printed space-separated
trust
check D 1 "--allowedTools Write 'Write(*)' Edit" "$W/a"
# B: nested repo under trusted parent -> ignored
mkdir -p "$W/b"; repo "$W/b/child"; allow "$W/b/child/.claude/settings.json"; trust "$W/b"
check B 1 "A parent folder is trusted" "$W/b/child"
# C: subfolder of trusted repo -> root settings.json not read, silently
repo "$W/c"; allow "$W/c/.claude/settings.json"; mkdir -p "$W/c/sub"; trust "$W/c"
check C 1 "is NOT read from here" "$W/c/sub"
# R1: tracked root settings.local.json, start in subfolder, untrusted -> ignored
repo "$W/r1"; allow "$W/r1/.claude/settings.local.json"; git -C "$W/r1" add -f .claude/settings.local.json; git -C "$W/r1" commit -qm x; mkdir -p "$W/r1/sub"; trust
check R1 0 "doesn't judge settings.local.json" "$W/r1/sub"
# R2: home directory -> user settings, exempt
mkdir -p "$HOME/.claude"; allow "$HOME/.claude/settings.json"
check R2 0 "Here ~/.claude/settings.json is your user settings file" "$HOME"
# R3: CLAUDE_CONFIG_DIR set but its .claude.json missing -> not trusted (don't fall back to ~)
trust "$W/a"; mkdir -p "$W/ccd"
check R3 1 "No Claude Code config at $W/ccd/.claude.json" "$W/a" CLAUDE_CONFIG_DIR="$W/ccd"
# R4: odd shapes don't crash or miscount
mkdir -p "$W/r4/.claude"; echo '{"permissions":["Write"]}' > "$W/r4/.claude/settings.json"
check R4a 0 "No problems found" "$W/r4"
echo '{"permissions":{"allow":"Write"}}' > "$W/r4/.claude/settings.json"
check R4b 0 "0 allow rule(s)" "$W/r4"
echo '{"projects":{"/x":"str"}}' > "$HOME/.claude.json"
check R4c 0 "No problems found" "$W/r4"
# R6: outside a repo, untracked settings.local.json applies under -p (interactive waits)
mkdir -p "$W/r6/.claude"; allow "$W/r6/.claude/settings.local.json"; trust
check R6 0 "doesn't judge settings.local.json" "$W/r6"
# Worktree: trust keyed on main checkout
repo "$W/m"; allow "$W/m/.claude/settings.json"; git -C "$W/m" add -f .claude/settings.json; git -C "$W/m" commit -qm s
git -C "$W/m" worktree add -q "$W/wt" -b wt 2>/dev/null; trust "$W/m"
check WT 0 "keyed on the main checkout" "$W/wt"
# R7: config home via CLAUDE_CONFIG_DIR=<dir>/.claude -> exempt (real run: applied, no warning)
mkdir -p "$W/x/.claude"; allow "$W/x/.claude/settings.json"; trust
check R7 0 "configuration home" "$W/x" CLAUDE_CONFIG_DIR="$W/x/.claude"
# R7b: home with CLAUDE_CONFIG_DIR elsewhere -> no claim about ~/.claude/settings.json being user settings
out=$(CLAUDE_CONFIG_DIR="$W/ccd" "$PY" "$T" "$HOME"); if grep -q "Here ~/.claude/settings.json" <<<"$out"; then fail=$((fail+1)); echo "FAIL R7b"; else pass=$((pass+1)); fi
# R8: git missing -> refuses to answer (exit 2), never "No problems found"
check R8 2 "git isn't on your PATH" "$W/c/sub" PATH=/nonexistent
# R9: untracked settings.local.json in untrusted repo -> applies under -p, interactive waits
repo "$W/r9"; allow "$W/r9/.claude/settings.local.json"; trust
check R9 0 "settings.local.json isn't judged" "$W/r9"
# R10: settings.local.json in a repo subfolder: listed (older versions left it there and it is still read)
mkdir -p "$W/r9/sub/.claude"; allow "$W/r9/sub/.claude/settings.local.json"
check R10 0 "Also found $W/r9/sub/.claude/settings.local.json" "$W/r9/sub"
# R11: managed allowManagedPermissionRulesOnly can't be tested without root-owned /etc; covered by reading code.
# R12: repo root is the home directory (dotfiles): not judged
git -C "$HOME" init -q; git -C "$HOME" commit -q --allow-empty -m i; mkdir -p "$HOME/proj/.claude"; allow "$HOME/proj/.claude/settings.json"; trust
check R12 0 "Not judged" "$HOME/proj"
rm -rf "$HOME/.git"
# R13: home directory with CLAUDE_CONFIG_DIR elsewhere: not judged (unverified)
check R13 0 "Not judged" "$HOME" CLAUDE_CONFIG_DIR="$W/ccd"
rm -rf "$W"
echo "trust-check tests: $pass passed, $fail failed"
[ "$fail" = 0 ]
