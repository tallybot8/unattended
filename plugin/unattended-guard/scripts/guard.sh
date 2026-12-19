#!/usr/bin/env bash
# PreToolUse guard for Bash. Exit 2 blocks the call; stderr is shown to the agent.
# A speed bump that catches common spellings, NOT a security boundary. A determined or
# confused agent can still find a way round it (e.g. writing a script and running it).
# The real controls: branch protection on the remote, credentials that can't do damage,
# and network isolation. Fails closed: if it can't read the command, it blocks.
block() { echo "guard.sh blocked: $1" >&2; exit 2; }
# Any exit other than 0 (allow) or 2 (block), e.g. a shell error, becomes a block.
trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then echo "guard.sh blocked: internal error (status $rc), blocking to be safe" >&2; exit 2; fi' EXIT
command -v jq >/dev/null 2>&1 || block "jq is not installed, so the guard can't inspect commands"
cmd=$(jq -r '.tool_input.command // empty') || block "could not parse hook input"
[ -n "$cmd" ] || exit 0

# 1. Commit messages. Guessing where a message ends inside arbitrary shell is how guards get
#    bypassed, so message text is skipped ONLY when the whole command is one `git commit` built
#    from plain words, -m '...' / -m "..." (no $ ` \ inside), and at most one single-quoted
#    heredoc (-F - <<'TAG' or -m "$(cat <<'TAG'") that ends the command. Anything else is checked
#    in full; the cost is a false positive, never a hidden command.
sw='[A-Za-z0-9_./=:,@%+-]+'
msg_sq="(-[A-Za-z]*m|--message)[ =]?'[^']*'"
msg_dq='(-[A-Za-z]*m|--message)[ =]?"[^"$`\\]*"'
commit_only() {  # prints the command without its message if it has the safe shape, else fails
  local s="$1" out="" seen_git=0 seen_commit=0 had_msg=0 want_arg=0 tok
  while [ -n "$s" ]; do
    [[ "$s" =~ ^[\ ]+(.*)$ ]] && s="${BASH_REMATCH[1]}"; [ -n "$s" ] || break
    if [ $seen_commit = 1 ] && { [[ "$s" =~ ^${msg_sq}(.*)$ ]] || [[ "$s" =~ ^${msg_dq}(.*)$ ]]; }; then
      s="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"; had_msg=1; [[ "$s" == "" || "$s" == " "* ]] || return 1; continue
    fi
    [[ "$s" =~ ^(${sw})(.*)$ ]] || return 1
    tok="${BASH_REMATCH[1]}"; s="${BASH_REMATCH[2]}"; [[ "$s" == "" || "$s" == " "* ]] || return 1
    if [ $seen_git = 0 ]; then [ "$tok" = git ] || return 1; seen_git=1
    elif [ $seen_commit = 0 ]; then
      if [ $want_arg = 1 ]; then want_arg=0
      elif [ "$tok" = commit ]; then seen_commit=1
      elif [[ "$tok" == -C || "$tok" == -c ]]; then want_arg=1
      elif [[ "$tok" == --* ]]; then :
      else return 1; fi
    fi
    out="$out $tok"
  done
  [ $seen_commit = 1 ] && [ $had_msg = 1 ] || return 1
  printf '%s' "$out"
}
c="$cmd"
if r=$(commit_only "$cmd"); then c="$r"   # newlines are only accepted inside quoted messages
elif [[ "$cmd" == *$'\n'* ]]; then
  first="${cmd%%$'\n'*}"; body="${cmd#*$'\n'}"
  if [[ "$first" =~ ^(.*[\ ])((-F|--file)[\ =]?-[\ ]+|(-m|--message)[\ =]?\"\$\(cat[\ ]+)\<\<\'([A-Za-z_][A-Za-z0-9_]*)\'$ ]]; then
    head="${BASH_REMATCH[1]}"; form="${BASH_REMATCH[2]}"; tag="${BASH_REMATCH[5]}"
    case "$form" in -m*|--message*) want_tail=$'\n)"';; *) want_tail="";; esac
    case "$body" in   # the body must contain no line starting with the tag except the final terminator
      *$'\n'"$tag"$want_tail|*$'\n'"$tag"$want_tail$'\n'|"$tag"$want_tail|"$tag"$want_tail$'\n')
        inner="${body%"$tag"$want_tail*}"
        if [[ $'\n'"$inner" != *$'\n'"$tag"* ]] && r=$(commit_only "$head-m ''"); then c="$r"; fi;;
    esac
  fi
fi

# 2. Normalise: join backslash-newline continuations, drop $'' / $"" splices, turn ${IFS}/$IFS and
#    commas (brace expansion like {rm,-rf,~}) into spaces, then strip quotes, braces and backslashes,
#    so '+main', "/" and ${HOME} are seen plainly. Goal: catch what a hurried or confused agent types.
#    Deliberate obfuscation can always get past a pattern matcher; that's what branch protection is for.
c=${c//$'\\\n'/}
c=${c//\$\'\'/}; c=${c//\$\"\"/}; c=${c//\$\{IFS\}/ }; c=${c//\$IFS/ }; c=${c//,/ }
pipe_sh='\|[[:space:]]*(sudo[[:space:]]+)?(env[[:space:]]+)?(/[^[:space:]]*/)?(ba|z|da|k|c|tc)?sh([[:space:]]+-[A-Za-z]+)*[[:space:]]*($|[;&|)])'
[[ "$c" =~ $pipe_sh ]] && block "piping text into a shell is not allowed unattended"
c=$(printf '%s' "$c" | tr -d "'\"{}\\\\") || block "could not normalise the command"
# 3. Split into simple commands on ; & | ( ) < > backticks and newlines, then check each one word by word.
segments=$(printf '%s' "$c" | tr ';&|()<>`\n' '\n\n\n\n\n\n\n\n\n') || block "could not split the command"
# An end marker: if the loop below can't read its input at all (e.g. no temp file for the here-string),
# it never sees the marker, and the guard blocks.
segments="$segments"$'\n'"__guard_end__"; saw_end=0
proj="${CLAUDE_PROJECT_DIR:-$PWD}"; proj="${proj%/}"; n_try=0; n_ok=0

while IFS= read -r seg; do
  [ "$seg" = "__guard_end__" ] && { saw_end=1; continue; }
  read -r -a w <<< "$seg" || block "could not read the command"
  [ "${#w[@]}" -gt 0 ] || continue
  n_try=$((n_try+1))
  sub=""; after_git=0; skip=0; has_rm=0; rm_recursive=0; bd=0; bf=0; targets=()
  for t in "${w[@]}"; do
    # git's subcommand is the first word after `git` that isn't an option (or an option's argument).
    if [ $after_git = 1 ] && [ -z "$sub" ]; then
      if [ $skip = 1 ]; then skip=0
        # git config keys are case-insensitive. nocasematch, not ${t,,} (macOS ships bash 3.2) and not a fork per word.
        shopt -s nocasematch
        case "$t" in alias.*|*.push=+*|*.push=:*|*.mirror=*) block "git config set on the command line is not allowed here ($t)";; esac
        case "$t" in *.fsmonitor=*|*pager=*|*.external=*|*command=*|*.hookspath=*|*editor=*|*.helper=*|*.program=*|*askpass=*|*pack=*|*.textconv=*|*.process=*|*.clean=*|*.smudge=*)
          case "${t#*=}" in cat|true|false|less|:|'') ;; *) block "git -c setting that runs a command is not allowed unattended ($t)";; esac;; esac
        shopt -u nocasematch
      elif [[ "$t" == -C || "$t" == -c || "$t" == --git-dir || "$t" == --work-tree || "$t" == --namespace || "$t" == --config-env || "$t" == --super-prefix || "$t" == --list-cmds ]]; then skip=1
      elif [[ "$t" == --config-env=* ]] && { shopt -s nocasematch; [[ "${t#--config-env=}" == alias.* ]]; r=$?; shopt -u nocasematch; [ $r = 0 ]; }; then block "git aliases set on the command line are not allowed unattended ($t)"
      elif [[ "$t" == -* ]]; then :
      else sub="$t"; fi
    fi
    case "$t" in git|*/git) after_git=1; sub=""; skip=0;; git-push|*/git-push|git-send-pack|*/git-send-pack) after_git=1; sub=push;; esac
    [ "$sub" = send-pack ] && sub=push
    # rm counts anywhere (sudo -u x rm, nice -n 5 rm, xargs -0 rm...), except as an argument of a
    # command that only reads or prints, so `grep -rn rm /usr/include` is fine. Targets = words after rm.
    if [ $has_rm = 1 ]; then targets+=("$t"); fi
    case "$t" in rm|*/rm) case "${w[0]}" in grep|egrep|fgrep|rg|ag|ack|echo|printf|ls|cat|man|which|type) ;; *) has_rm=1;; esac;; esac
    # Secrets files: .env and .env.<anything> (also --opt=.env, @.env, globs like .en? or .e[n]v), not templates.
    case "$t" in
      *.env.example|*.env.sample|*.env.template|*.env.dist) ;;
      .env|.env.*|*/.env|*/.env.*|*=.env|*=.env.*|@.env|@.env.*|*=@.env|.env[*?[]*|*/.env[*?[]*) block "secrets files are off limits ($t)";;
      .[e?*[]*) [[ "$t" == *[*?[]* && .env == $t ]] && block "secrets files are off limits ($t)";;
    esac
    case "$sub" in
      push)
        case "$t" in
          --forc*|--force*|--mi*|--de*|--pru*|+*|:*) block "force-push, mirror or branch deletion is not allowed unattended ($t)";;
          --*) ;;
          -*[fd]*) block "force-push or branch deletion is not allowed unattended ($t)";;
          *:+*|*:|*\$*:*|*\$*+*) block "force-push or deletion refspec is not allowed ($t)";;
        esac;;
      branch)
        case "$t" in --de*) bd=1;; --forc*) bf=1;; --*) ;; -*D*) bd=1; bf=1;; -*) [[ "$t" == *d* ]] && bd=1; [[ "$t" == *f* ]] && bf=1;; esac
        [ $bd = 1 ] && [ $bf = 1 ] && block "force-deleting a branch is not allowed unattended";;
      reset) [[ "$t" == --ha* ]] && block "git reset --hard is not allowed unattended";;
      rebase) case "$t" in -i|--int*|-[a-z]*i*) [[ "$t" == --* && "$t" != --int* ]] || block "interactive rebase is not allowed unattended";; esac;;
      gc) case "$t" in --pru*) block "git gc --prune is not allowed unattended";; esac;;
      update-ref) [[ "$t" == -d || "$t" == --stdin ]] && block "git update-ref -d/--stdin is not allowed unattended";;
      reflog) [ "$t" = expire ] && block "git reflog expire is not allowed unattended";;
      filter-branch|filter-repo) block "history rewrites are not allowed unattended";;
    esac
    if [ $has_rm = 1 ]; then
      case "$t" in
        --r*) rm_recursive=1;;
        --*) ;;
        -*[rR]*) rm_recursive=1;;
      esac
    fi
  done
  if [ $has_rm = 1 ] && [ $rm_recursive = 1 ]; then
    for t in "${targets[@]}"; do
      case "$t" in
        /|/\*|'~'*|\$HOME|\$HOME/*|..|../*|*/..|*/../*) block "recursive delete outside the working tree ($t)";;
        .|./|.//|\*|./\*|.git|./.git|.git/|./.git/|.\*) block "recursive delete of the whole working tree or .git ($t)";;
        /*) n="$t"; while [[ "$n" == *//* ]]; do n="${n//\/\//\/}"; done; n="${n%/}"
            [[ "$n" == "$proj"/?* ]] || block "recursive delete outside the project, or of the project itself ($t)";;
      esac
    done
  fi
  n_ok=$((n_ok+1))
done <<< "$segments"
# Fail closed: a shell error inside the loop (e.g. an unsupported expansion in an old bash)
# aborts the loop and lands here. Only a loop that finished every segment may allow the command.
[ "${n_try:-0}" = "${n_ok:-0}" ] && [ "$saw_end" = 1 ] || block "the guard hit an internal error, so it blocks to be safe"
exit 0
