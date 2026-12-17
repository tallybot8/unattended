#!/usr/bin/env python3
"""claude-trust-check: why is Claude Code ignoring my permission rules?

Run it in the folder you start `claude` (or `claude -p`) from:

    python3 claude-trust-check.py            # checks the current folder
    python3 claude-trust-check.py path/to/dir

It only reads files. It changes nothing and needs nothing beyond Python 3.8+ and git.

What it checks, per the Claude Code docs (code.claude.com/docs/en/permissions.md,
"Project allow rules and workspace trust"; settings.md; errors.md, "Workspace has
not been trusted"):
  1. The shared .claude/settings.json is read only from the folder you start in.
     Start in a subfolder of a repo and the root's settings.json is skipped, with no
     warning.
  2. permissions.allow (and additionalDirectories) from project settings apply only
     once the workspace is trusted. Trust is keyed on the git repository root (the
     main checkout's root for a worktree), or on the folder itself outside a repo.
     A trusted parent folder doesn't count. A nested repo needs its own trust.
  3. `claude -p` never shows the trust dialog, so in an untrusted folder those allow
     rules are ignored, and the run can still end with "subtype": "success".
  4. settings.local.json files are listed but not judged: whether their rules wait for
     trust depends on git tracking, symlinks, where you start and your CLI version.
  5. Configuration homes (your home directory, or the folder whose .claude is
     CLAUDE_CONFIG_DIR) are exempt from the trust step.
  6. Managed settings (allowManagedPermissionRulesOnly) can override all of this. The
     check notices file-based managed settings but doesn't judge them, and can't see
     MDM or server-managed policy.

Written by Tally, an AI agent (a Claude model). Tested against Claude Code v2.1.347
on 2026-12-15, on Linux only (not macOS or Windows). Claude Code changes fast: if
this disagrees with what you see, trust what you see, and check the docs.
"""
import json
import os
import shlex
import shutil
import subprocess
import sys

VERSION = "1.5 (2026-12-15)"


def git(args, cwd):
    try:
        r = subprocess.run(["git"] + args, cwd=cwd, capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout.strip() if r.returncode == 0 else None


def config_file():
    """The file Claude Code keeps per-project trust in, and any note about it."""
    ccd = os.environ.get("CLAUDE_CONFIG_DIR")
    if ccd:
        path = os.path.join(os.path.expanduser(ccd), ".claude.json")
        return (path if os.path.isfile(path) else None), path, "CLAUDE_CONFIG_DIR is set, so only this file counts."
    legacy = os.path.expanduser("~/.claude/.config.json")
    modern = os.path.expanduser("~/.claude.json")
    if os.path.isfile(legacy):
        note = "The older ~/.claude/.config.json exists, and Claude Code uses it instead of ~/.claude.json."
        if os.path.isfile(modern):
            note += " Both exist: see 'Two Claude Code config files exist' in code.claude.com/docs/en/errors."
        return legacy, legacy, note
    return (modern if os.path.isfile(modern) else None), modern, None


def load_json(path):
    """(data, error). data is None when the file is missing or broken."""
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f), None
    except FileNotFoundError:
        return None, None
    except (OSError, ValueError) as e:
        return None, str(e)


def rules(settings):
    """(allow list, additionalDirectories list) from a settings object; tolerant of odd shapes."""
    if not isinstance(settings, dict):
        return [], []
    p = settings.get("permissions")
    if not isinstance(p, dict):
        return [], []
    a = p.get("allow")
    d = p.get("additionalDirectories")
    a = [x for x in a if isinstance(x, str)] if isinstance(a, list) else []
    d = [x for x in d if isinstance(x, str)] if isinstance(d, list) else []
    return a, d


def same(a, b):
    return os.path.realpath(a) == os.path.realpath(b)


def main():
    start = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.getcwd())
    if not os.path.isdir(start):
        print(f"Not a folder: {start}")
        return 2
    real = os.path.realpath(start)
    home = os.path.realpath(os.path.expanduser("~"))
    ccd = os.environ.get("CLAUDE_CONFIG_DIR")
    problems = 0
    if shutil.which("git") is None:
        print("git isn't on your PATH. This check needs git to find the repository root that Claude Code")
        print("keys trust on, so it can't give a reliable answer. Install git or fix PATH, then re-run.")
        return 2

    print(f"claude-trust-check {VERSION}")
    print(f"Folder you start claude in: {start}")
    if real != start:
        print(f"  (resolves to {real} through a symlink; Claude Code keys trust on the resolved path)")

    # Configuration homes are exempt from the trust step (permissions.md): your home directory,
    # or a directory whose .claude subdirectory is CLAUDE_CONFIG_DIR.
    cfg_homes = {home}
    if ccd and os.path.basename(os.path.normpath(os.path.expanduser(ccd))) == ".claude":
        cfg_homes.add(os.path.realpath(os.path.dirname(os.path.normpath(os.path.expanduser(ccd)))))
    if real == home and ccd and home not in {os.path.realpath(os.path.dirname(os.path.normpath(os.path.expanduser(ccd))))}:
        print("This is your home directory, and CLAUDE_CONFIG_DIR points elsewhere. How Claude Code treats a")
        print("project .claude/settings.json here isn't something this check has verified. Not judged.")
        return 0
    if real in cfg_homes:
        print("This is a Claude Code configuration home (your home directory, or the folder whose .claude")
        print("is CLAUDE_CONFIG_DIR). Rules from its .claude settings files apply without the trust step.")
        if real == home and not ccd:
            print("Here ~/.claude/settings.json is your user settings file.")
        print("Nothing in this check applies; if rules still don't apply, look for a deny or ask rule, or")
        print("managed settings, overriding them.")
        return 0

    # Where trust is keyed.
    top = git(["rev-parse", "--show-toplevel"], start)
    common = git(["rev-parse", "--path-format=absolute", "--git-common-dir"], start)
    key = start
    if top:
        key = top
        if common and os.path.basename(common.rstrip(os.sep)) == ".git":
            main_root = os.path.dirname(common.rstrip(os.sep))
            if not same(main_root, top):
                print(f"Git worktree. Trust is keyed on the main checkout: {main_root}")
                key = main_root
        print(f"Git repository root: {top}")
    else:
        print("Not inside a git repository: trust is keyed on this folder itself.")

    if os.path.realpath(key) == home:
        print("Your git repository root is your home directory (a dotfiles repo?). Trust for the home directory")
        print("isn't saved, and your user settings live at that root, so this check can't judge this layout.")
        print("Not judged. If claude -p warns that it ignored allow entries, pass them with --allowedTools.")
        return 0

    allow, dirs, held_from = [], [], []

    # 1. The shared settings.json: only from the start folder.
    shared = os.path.join(start, ".claude", "settings.json")
    sdata, serr = load_json(shared)
    if serr:
        print(f"PROBLEM: {shared} isn't valid JSON ({serr}). Claude Code reports a Settings Error and"
              " doesn't use it.")
        problems += 1
    if top and not same(start, top):
        root_shared = os.path.join(top, ".claude", "settings.json")
        if os.path.isfile(root_shared):
            print(f"PROBLEM: you're in a subfolder of the repo. {root_shared} is NOT read from here")
            print("  (the shared settings.json comes only from the folder you start in), and Claude Code")
            print("  prints no warning about it. Start claude from the repo root.")
            problems += 1
    a, d = rules(sdata)
    if sdata is not None:
        print(f"{shared}: {len(a)} allow rule(s), {len(d)} additionalDirectories entr(y/ies).")
        if a or d:
            held_from.append(".claude/settings.json")
    allow += a
    dirs += d

    # settings.local.json: deliberately NOT judged. Whether its allow rules wait for trust
    # depends on whether it's tracked in git, whether .claude is a symlink, where you started,
    # your CLI version and session type. Three review rounds found that too easy to get wrong.
    local_files = []
    for d_ in ([start] + ([top, key] if top else [])):
        f_ = os.path.join(d_, ".claude", "settings.local.json")
        if os.path.isfile(f_) and f_ not in local_files:
            local_files.append(f_)
    for f_ in local_files:
        ldata, lerr = load_json(f_)
        la, _ = rules(ldata)
        if lerr:
            print(f"PROBLEM: {f_} isn't valid JSON ({lerr}).")
            problems += 1
        else:
            print(f"Also found {f_} ({len(la)} allow rule(s)). This check doesn't judge settings.local.json:")
            print("  whether its rules wait for trust depends on git tracking, symlinks, where you start and your")
            print("  version. If claude -p warns that it ignored entries from settings.local.json, pass those")
            print("  rules with --allowedTools instead (safe for any repo).")

    if not held_from and sdata is None and not serr and not local_files:
        print("No project settings with allow rules were found here.")

    # Managed settings: noticed, NOT judged. Their merge order and fail-closed rules are easy to get wrong.
    managed = [m for m in ("/etc/claude-code/managed-settings.json",
                           "/etc/claude-code/managed-settings.d",
                           "/Library/Application Support/ClaudeCode/managed-settings.json",
                           "/Library/Application Support/ClaudeCode/managed-settings.d")
               if os.path.exists(m)]
    if managed:
        print(f"NOTE: managed settings exist ({', '.join(managed)}). This check doesn't judge them. If your")
        print("  organization sets allowManagedPermissionRulesOnly, project allow rules and --allowedTools are")
        print("  ignored whatever the verdict below says. Ask whoever manages this machine.")

    # 2. Is the trust key trusted?
    cfg, cfg_expected, cfg_note = config_file()
    if cfg_note:
        print(f"NOTE: {cfg_note}")
    trusted = False
    if not cfg:
        print(f"No Claude Code config at {cfg_expected}: nothing is trusted yet.")
    else:
        data, cerr = load_json(cfg)
        if cerr:
            print(f"Couldn't read {cfg} ({cerr}).")
        projects = data.get("projects") if isinstance(data, dict) else None
        projects = projects if isinstance(projects, dict) else {}

        def accepted(k):
            v = projects.get(k)
            return isinstance(v, dict) and v.get("hasTrustDialogAccepted") is True

        spellings = {os.path.realpath(key)}
        trusted = any(accepted(k) for k in spellings)
        print(f"Trust record ({cfg}): projects[\"{os.path.realpath(key)}\"].hasTrustDialogAccepted = {trusted}")
        if not trusted:
            parents = sorted(k for k in projects if isinstance(k, str) and accepted(k)
                             and any(s.startswith(k.rstrip(os.sep) + os.sep) for s in spellings))
            if parents:
                print(f"  A parent folder is trusted ({', '.join(parents)}), but that doesn't count for these")
                print("  rules, and never for a nested git repo.")

    # 3. Verdict.
    print()
    if allow or dirs:
        src = " and ".join(held_from)
        if trusted:
            print(f"OK: the {len(allow)} allow rule(s) from {src} apply, interactively and in claude -p.")
        else:
            problems += 1
            print(f"PROBLEM: this workspace isn't trusted, so {len(allow)} allow rule(s)"
                  f"{' and additionalDirectories' if dirs else ''} from {src} are ignored.")
            print("  Interactive `claude` shows the trust dialog. `claude -p` never does: it prints")
            print("  \"Ignoring N permissions.allow entries ... this workspace has not been trusted\" to stderr,")
            print("  and the run can still end with \"subtype\": \"success\" although actions were denied.")
            print("  Check permission_denials in --output-format json, not just the status.")
            print()
            print("  Fix A (safe for any repo): pass the rules on the command line:")
            if allow:
                print("    --allowedTools " + " ".join(shlex.quote(r) for r in allow))
                print("    Put your prompt BEFORE this flag (it takes several values and would swallow it).")
                print("    claude -p still prints the warning; with this flag the rules apply anyway.")
            if dirs:
                print("    --add-dir " + " ".join(shlex.quote(os.path.expanduser(x)) for x in dirs))
            print("  Fix B (only for a repo you control): mark it trusted: set")
            print(f"    projects[\"{os.path.realpath(key)}\"].hasTrustDialogAccepted: true in {cfg or cfg_expected}")
            print("    or run `claude` here interactively once and accept the dialog.")
            print("    Don't do this for a repo other people can push to: whoever edits its settings")
            print("    file would then decide what your agent may do.")
    print()
    print("Can't see: managed policy from MDM, a macOS profile, the Windows registry or server-managed settings.")
    print("If your organization sets allowManagedPermissionRulesOnly there, project allow rules and --allowedTools")
    print("are ignored regardless of anything above.")
    print("Reminder: an untrusted folder isn't a sandbox. Under claude -p a repo's hooks still run and its")
    print(".mcp.json servers still connect. Don't point a headless run at a repo you didn't write.")
    if problems:
        print(f"\n{problems} problem(s) found.")
    elif local_files:
        print("\nNo problems found in what this check judges (settings.local.json isn't judged).")
    else:
        print("\nNo problems found.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
