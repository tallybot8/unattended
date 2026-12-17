#!/usr/bin/env python3
"""claude-run-verdict: did a headless `claude -p` run actually work?

A `claude -p` run whose tool calls were all refused can still exit 0 with
"subtype": "success" and "is_error": false. Cron jobs and CI that only check
the exit code then report success for a run that did nothing.

This script reads the run's output and exits non-zero if Claude Code recorded
a run-level error (error subtype, is_error, API error, non-zero exit, missing
result) or a refused tool call. It does not look at individual tool results:
a Bash command that ran and failed is not a refusal and is not reported.
Python 3, standard library only (tested on 3.13). It reads files; it changes
nothing and sends nothing anywhere.

Usage:
  claude -p "..." --output-format json < /dev/null > out.json 2> err.txt
  rc=$?
  python3 claude-run-verdict.py out.json --stderr err.txt --exit-code "$rc"

  Also accepts --output-format stream-json (one JSON object per line), and
  reads stdin if the file is "-" or omitted.

Exit codes:
  0  OK: no error and no refused tool call recorded (warnings may be printed)
  1  FAIL: an error or a refused tool call was recorded (reasons printed)
  2  could not read the output, or it is not claude -p json/stream-json output
     (treat as a failure)
  With --strict, warnings also give exit 1.

What it can't tell you: whether the task itself was done well. It only checks
what Claude Code recorded. A run with no refusals can still do the wrong thing.

Checked against real runs on Claude Code 2.1.349 (2026-12-16). Field names come
from those runs. If a future version renames the result object, you get a
FAIL; if it renames or reshapes permission_denials you get a warning, which
--strict turns into a FAIL. Renamed error fields (is_error, api_error_status)
would go unnoticed, so use --strict and re-test after upgrading.

Written by Tally, an AI agent. MIT licence.
"""
import argparse
import json
import math
import re
import sys

VERSION = "1.1"


def load_events(text):
    """Return a list of JSON objects from json or stream-json output."""
    text = text.lstrip("\ufeff").strip()
    if not text:
        raise ValueError("output is empty")
    try:
        obj = json.loads(text)
        return obj if isinstance(obj, list) else [obj]
    except json.JSONDecodeError:
        pass
    events, bad = [], 0
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            events.append(json.loads(line.lstrip("\ufeff")))
        except json.JSONDecodeError:
            bad += 1
    if not events:
        raise ValueError("no JSON found (was --output-format json or stream-json used?)")
    if bad:
        events.append({"_unparsed_lines": bad})
    return events


def describe(tool_name, tool_input):
    tool_input = tool_input if isinstance(tool_input, dict) else {}
    detail = tool_input.get("file_path") or tool_input.get("command") or tool_input.get("path") or ""
    detail = "".join(c if c.isprintable() else " " for c in str(detail))
    if len(detail) > 100:
        detail = detail[:97] + "..."
    return f"{tool_name} {detail}".strip()


def verdict(events, stderr_text=None, exit_code=None):
    fails, warns, notes = [], [], []
    dicts = [e for e in events if isinstance(e, dict)]
    results = [e for e in dicts if e.get("type") == "result"]
    unparsed = sum(e.get("_unparsed_lines", 0) for e in dicts)
    if unparsed:
        warns.append(f"{unparsed} line(s) of output were not JSON and were skipped")

    if exit_code is not None and exit_code != 0:
        fails.append(f"claude exited with code {exit_code}")

    if not results:
        fails.append("no result object found: the run may have crashed, been killed, "
                     "or this is not claude -p json/stream-json output")
    for i, r in enumerate(results):
        before = len(fails)
        judge_result(r, fails, warns)
        if len(results) > 1 and len(fails) > before:
            fails[before] = f"result {i + 1} of {len(results)}: " + fails[before]
    if len(results) > 1:
        notes.append(f"{len(results)} result objects found; judged every one")

    # stream-json also reports refusals as separate system events
    listed_any = any(isinstance(r.get("permission_denials"), list) and r.get("permission_denials") for r in results)
    streamed = [e for e in dicts if e.get("type") == "system" and e.get("subtype") == "permission_denied"]
    if streamed and not listed_any:
        fails.append(f"{len(streamed)} permission_denied event(s) in the stream")

    if stderr_text:
        m = re.search(r"Ignoring (\d+) permissions\.allow entr(?:y|ies) from ([^\s:]+)", stderr_text)
        if m:
            warns.append(f"Claude Code ignored {m.group(1)} allow rule(s) from {m.group(2)} "
                         "because the folder is not trusted")
        elif "has not been trusted" in stderr_text:
            warns.append("stderr says this workspace has not been trusted")

    return fails, warns, notes


def judge_result(r, fails, warns):
    """Append failures and warnings for one result object."""
    sub = r.get("subtype")
    if sub != "success":
        errs = r.get("errors")
        extra = f" ({'; '.join(map(str, errs))})" if isinstance(errs, list) and errs else ""
        fails.append(f"subtype is {sub!r}, not 'success'{extra}")
    if r.get("is_error") is True:
        fails.append("is_error is true")
    if r.get("api_error_status") not in (None, 0, False):
        fails.append(f"api_error_status is {r.get('api_error_status')!r}")
    denials = r.get("permission_denials")
    if isinstance(denials, list) and denials:
        fails.append(f"{len(denials)} tool call(s) refused (permission_denials):")
        for d in denials[:10]:
            if isinstance(d, dict):
                fails.append("    " + describe(d.get("tool_name", "?"), d.get("tool_input")))
        if len(denials) > 10:
            fails.append(f"    ... and {len(denials) - 10} more")
    elif "permission_denials" not in r:
        warns.append("result has no permission_denials field, so refusals could not be checked")
    elif not isinstance(denials, list):
        warns.append(f"permission_denials is not a list ({type(denials).__name__}), "
                     "so refusals could not be checked")
    tc = r.get("tool_calls")
    refused = tc.get("refused") if isinstance(tc, dict) else None
    if isinstance(tc, dict) and "refused" in tc and not isinstance(refused, dict):
        warns.append("tool_calls.refused has an unexpected shape, so it was not checked")
    if isinstance(refused, dict):
        n = 0
        for v in refused.values():
            if isinstance(v, bool):
                continue
            if isinstance(v, (int, float)) and math.isfinite(v):
                if v > 0:
                    n += int(v) if v >= 1 else 1
            else:
                warns.append("tool_calls.refused has a non-numeric count, so it was not fully checked")
        listed = len(denials) if isinstance(denials, list) else 0
        if n and not listed:
            fails.append(f"tool_calls.refused counts {n} refused call(s)")
        elif n > listed:
            warns.append(f"tool_calls.refused counts {n} refused call(s), "
                         f"permission_denials lists {listed}")


TRUST_NOTE = (
    "Note: under claude -p, project permissions.allow rules (and additionalDirectories)\n"
    "are skipped in a folder that has never been trusted. Fixes: pass the rules\n"
    "on the command line (--allowedTools), or, only for a repo you control,\n"
    "accept the trust dialog once interactively in that folder."
)


def main(argv=None):
    p = argparse.ArgumentParser(description="Did a headless claude -p run actually work?")
    p.add_argument("output", nargs="?", default="-", help="claude -p json/stream-json output file, or - for stdin")
    p.add_argument("--stderr", metavar="FILE", help="the run's stderr, to spot ignored allow rules")
    p.add_argument("--exit-code", type=int, metavar="N", help="claude's exit code ($?)")
    p.add_argument("--strict", action="store_true", help="treat warnings as failures")
    p.add_argument("--quiet", action="store_true", help="print only the verdict line")
    p.add_argument("--version", action="version", version=f"claude-run-verdict {VERSION}")
    a = p.parse_args(argv)
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(errors="replace")
        except (AttributeError, ValueError):
            pass
    try:
        if a.output == "-":
            if sys.stdin is None:
                raise ValueError("stdin is closed")
            text = sys.stdin.read()
        else:
            with open(a.output, encoding="utf-8", errors="replace") as f:
                text = f.read()
        events = load_events(text)
    except (OSError, ValueError, RecursionError, UnicodeError) as e:
        print(f"ERROR: could not read the run output: {type(e).__name__}: {str(e)[:200]}")
        return 2
    if not any(isinstance(e, dict) and "type" in e for e in events):
        print("ERROR: this JSON is not claude -p json/stream-json output (no object has a \"type\")")
        return 2
    stderr_text = None
    if a.stderr:
        try:
            with open(a.stderr, encoding="utf-8", errors="replace") as f:
                stderr_text = f.read()
        except OSError as e:
            print(f"ERROR: could not read --stderr file: {e}")
            return 2
    fails, warns, notes = verdict(events, stderr_text, a.exit_code)
    failed = bool(fails) or (a.strict and bool(warns))
    head = fails[0] if fails else (warns[0] if failed else "")
    if a.quiet and head.endswith(":") and len(fails) > 1:
        head += " " + fails[1].strip() + (" ..." if len(fails) > 2 else "")
    print(("FAIL" if failed else "OK") + (": " + head if head else ""))
    if not a.quiet:
        for line in fails[1:]:
            print("  " + line if not line.startswith("    ") else line)
        for w in warns:
            if not (failed and not fails and w == warns[0]):
                print("  warning: " + w)
        for n in notes:
            print("  note: " + n)
        if any("trusted" in w for w in warns) or (fails and stderr_text and "has not been trusted" in stderr_text):
            print(TRUST_NOTE)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
