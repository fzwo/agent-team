#!/bin/bash
# Start a named, remote-controllable engineering shift on this Mac from any shell or session:
#   shift-start.sh <repo-folder> [--model opus] [--mode auto] [--keep-ended | --close-after 10] [--not-chained]
#   shift-start.sh <repo-folder> --leftovers     list processes left in the folder, start nothing
#   shift-start.sh <repo-folder> --began N       exit 0 if the state file shows shift N started or ended, or a later shift; else 1 (2 on a bad call)
# Names it "<Project> shift <N>" (N from the state file's Shift: line, plus one), starts an
# interactive claude session with Remote Control inside a detached tmux session, and sends
# "/agent-team:shift" as its first message. The session then shows up in the Claude app.
# An ending shift starts its successor with the same command (the shift skill), once its state file is
# merged; the session's Claude Code state is cleared from the new claude's environment. Only the newest
# session of a project stays open (the owner's rule, 2026-12-28): once the new shift has reported its start,
# the project's other ended sessions are closed, the one this script runs in --close-after minutes later,
# each unless something says it is in use (a client attached, the screen changing, a process other than
# claude and its MCP servers running in it, a shift number not below the new one): then it is kept and the
# reason said. --keep-ended lists them and closes none. It can wait
# up to ten minutes for the shift to report, so from a Claude session run it in the background or with a
# long tool timeout; the tmux session survives the script either way. Needs tmux (brew install tmux).
set -eu
dir=""; model="opus"; mode="auto"; leftovers_only=""; began_n=""; close_after=10; not_chained=""; keep_ended=""
while [ $# -gt 0 ]; do
  case "$1" in
    --leftovers) leftovers_only=1; shift ;;   # only print the leftover listing for the folder and exit
    --began) began_n="${2:-}"; case "$began_n" in ''|*[!0-9]*) echo "--began needs a shift number" >&2; exit 2 ;; esac; shift 2 ;;   # exit 0/1: the state file shows shift N started
    --model) model="${2:-}"; [ -n "$model" ] || { echo "--model needs a value" >&2; exit 2; }; shift 2 ;;
    --mode) mode="${2:-}"; [ -n "$mode" ] || { echo "--mode needs a value" >&2; exit 2; }; shift 2 ;;
    --not-chained) not_chained=1; shift ;;   # the owner asked the ended session for this start: it counts as a person's start
    --close-ended) shift ;;   # the default since 0.4.62; accepted so an older CLAUDE.md or habit keeps working
    --keep-ended) keep_ended=1; shift ;;   # list the project's ended sessions and close none (CLAUDE.md's `Shift sessions: keep`)
    --close-after) close_after="${2:-}"; case "$close_after" in ''|*[!0-9]*) echo "--close-after needs minutes" >&2; exit 2 ;; esac; close_after=$((10#$close_after)); shift 2 ;;   # minutes after the new shift reports until the ended session that started it closes
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) dir="$1"; shift ;;
  esac
done
[ -n "$dir" ] || { echo "usage: shift-start.sh <repo-folder> [--model opus] [--mode auto] [--keep-ended | --close-after 10] [--not-chained] [--leftovers] [--began N]" >&2; exit 2; }
[ -d "$dir" ] || { echo "shift-start.sh: no such folder: $dir" >&2; exit 2; }
dir=$(cd "$dir" && pwd -P)
# The working directory of a process: lsof on macOS, /proc elsewhere; empty when unknown. lsof lives in /usr/sbin on
# macOS, which a shell's PATH may lack (a Mac session's did, 2026-12-31, and --leftovers then missed every watcher).
# AGENT_TEAM_LSOF names the binary, or "none" for a machine without one (the suite uses it: hiding lsof from PATH is not
# enough once /usr/sbin is tried).
case "${AGENT_TEAM_LSOF:-}" in none) lsof_bin="" ;; ?*) lsof_bin="$AGENT_TEAM_LSOF" ;;
  *) lsof_bin=$(command -v lsof 2>/dev/null || true); [ -n "$lsof_bin" ] || { [ -x /usr/sbin/lsof ] && lsof_bin=/usr/sbin/lsof; } || true ;; esac
[ -z "$lsof_bin" ] || { [ -f "$lsof_bin" ] && [ -x "$lsof_bin" ]; } || { echo "shift-start.sh: AGENT_TEAM_LSOF names $lsof_bin, which is not an absolute path to an executable file; working as if there were no lsof" >&2; lsof_bin=""; }
cwd_of() { { [ -n "$lsof_bin" ] && "$lsof_bin" -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1; } || true; [ -e "/proc/$1/cwd" ] && readlink "/proc/$1/cwd" 2>/dev/null || true; }
# Processes an earlier session left behind in this folder (a wait loop that never ended, a watcher
# started with `&`) outlive it; the new session is not allowed to stop another session's processes,
# the owner is. Listed only; nothing is killed here. Candidates: anything that names the folder on its
# command line, and any watcher whose working directory is the folder or inside it (a watcher's folder
# is its cwd, not on its command line; a watcher of another project is another shift's, not a leftover).
# Excluded narrowly, by the command's own name, not by substring: a session's shell carries "claude"
# in its argv (the shell-snapshot path), and that is exactly what a leftover looks like. An ended shift's
# session that is kept (--keep-ended, or a reason) keeps its watcher, which is listed here; a closed one's dies with it.
list_leftovers() {
  local d="$1" left watchers pid cwd line keep=""
  # Named on the command line: the folder itself, or a path inside it; not a sibling whose name merely
  # starts with it (Project2 is not Project). Each occurrence is judged by the characters around it:
  # after it, the end of the line, "/" or a shell delimiter; when a quote opens it, the same quote or "/"
  # must close it, so a quoted "Project copy" is not Project. An unquoted argument containing a space
  # cannot be told from two arguments in ps output, so "cd /x/Project copy" written without quotes is
  # still listed, and so is a longer path that ends with the folder's (a backup volume's copy), since on
  # macOS the same folder is reachable under /System/Volumes/Data as well; the folder path is passed
  # through the environment, since awk -v would unescape it.
  left=$( { ps -axo pid=,etime=,command= 2>/dev/null | grep -F -- "$d" || true; } )
  left=$(printf '%s\n' "$left" | D="$d" awk '
    BEGIN { d = ENVIRON["D"]; n = length(d); delim = " \t;)(|&<>:,=`" }
    {
      s = $0; off = 0; ok = 0
      while ((i = index(s, d)) > 0) {
        pos = off + i
        before = (pos > 1) ? substr($0, pos - 1, 1) : ""
        after = substr($0, pos + n, 1)
        if (after == "" || after == "/") ok = 1
        else if (before == "\047" || before == "\"") { if (after == before) ok = 1 }
        else if (after == "\047" || after == "\"" || index(delim, after) > 0) ok = 1
        if (ok) break
        s = substr(s, i + 1); off = pos
      }
      if (ok) print
    }' || true)
  watchers=$( { ps -axo pid=,etime=,command= 2>/dev/null | grep -F 'watch-github.py' || true; } )
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    pid=$(printf '%s' "$line" | awk '{print $1}'); cwd=$(cwd_of "$pid" | head -1)
    case "$cwd" in "$d"|"$d"/*) keep="$keep$line
" ;; esac
  done <<EOF
$watchers
EOF
  left=$(printf '%s\n%s' "$left" "$keep" | sort -u | awk 'NF >= 3 { c=$3; sub(/.*\//, "", c); if (c == "claude" || c == "tmux" || c == "grep" || c == "awk" || c == "ps" || c == "sort") next; if ($0 ~ /remote-control|shift-start/) next; print }' || true)
  if [ -n "$left" ]; then
    echo "note: processes still mention $d or watch it (not stopped; a shift cannot kill another session's processes). If they are leftovers of an earlier session, stop them by pid:" >&2
    printf '%s\n' "$left" | head -10 | sed 's/^/  /' >&2
  fi
}
# A shift has begun when the state file says so: the skill's first housekeeping commit writes "Shift: N started"
# and merges it, so origin/main or the working tree carries the line within minutes. The screen is only a
# fast path: Claude Code redraws in place, tmux keeps little of it, and a session may announce the start
# only in its thinking (the first project's shift 6, 2026-11-06, where the old screen check waited ten minutes for nothing).
# origin/main is read through a scratch git directory, never by fetching in the session's own repository:
# a fetch there races the session's first `git pull` (FETCH_HEAD and origin/main are shared) and makes it fail.
# The working-tree line counts only when the file changed after this script started ($3, a stamp file): a dead
# earlier shift of the same number can have left the line behind. `--began` has no stamp and takes the line as is.
scratch_git=""
# "Begun" is: the line shows shift N started or ended, or any later shift (a shift cannot end without starting).
began_line() { awk -v n="$1" '/^Shift: *[0-9]+ (started|ended)/ { sub(/^Shift: */, ""); split($0, a, " "); if (a[1] + 0 >= n + 0) found = 1 } END { exit found ? 0 : 1 }'; }
shift_began() {   # $1 = n, $2 = dir, $3 = stamp file or empty
  if [ -z "$3" ] || [ "$2/.agent-team/state.md" -nt "$3" ]; then
    began_line "$1" < "$2/.agent-team/state.md" 2>/dev/null && return 0
  fi
  local url; url=$(git -C "$2" remote get-url origin 2>/dev/null) || return 1
  # The URL is added as a remote once (it then stays off every poll's command line); the first depth-1 fetch
  # brings main's tree once per start, later polls are incremental.
  if [ -z "$scratch_git" ]; then scratch_git=$(mktemp -d "${TMPDIR:-/tmp}/shift-start.XXXXXX") || return 1; git init -q --bare "$scratch_git" 2>/dev/null || return 1; git --git-dir="$scratch_git" remote add origin "$url" 2>/dev/null || return 1; fi
  if ! git --git-dir="$scratch_git" fetch -q --depth 1 origin main 2>/dev/null; then
    [ -n "${fetch_warned:-}" ] || echo "note: could not fetch origin/main to read the state file (offline, or a relative origin URL); only the working tree is checked" >&2
    fetch_warned=1; return 1
  fi
  git --git-dir="$scratch_git" show FETCH_HEAD:.agent-team/state.md 2>/dev/null | began_line "$1"
}
trap '[ -n "$scratch_git" ] && rm -rf "$scratch_git"' EXIT
if [ -n "$began_n" ]; then if shift_began "$began_n" "$dir" ""; then exit 0; else exit 1; fi; fi
if [ "$leftovers_only" = 1 ]; then list_leftovers "$dir"; exit 0; fi
command -v tmux >/dev/null || { echo "tmux is not installed; brew install tmux" >&2; exit 1; }
command -v claude >/dev/null || { echo "claude is not on the PATH" >&2; exit 1; }
project=$(sed -n 's/^# \(.*\)/\1/p' "$dir/CLAUDE.md" 2>/dev/null | grep -v -i -e 'team process' -e 'how this repo' | head -1 | sed 's/ *<!--.*//; s/:.*//; s/ and .*//')
[ -n "$project" ] || project=$(basename "$dir")
# The skill writes the shift number through a merge on GitHub, so read it from origin/main,
# not from a local checkout that may be behind; fall back to the working tree if offline.
if git -C "$dir" fetch -q origin main 2>/dev/null; then
  state=$(git -C "$dir" show origin/main:.agent-team/state.md 2>/dev/null || true)
else
  echo "could not fetch origin/main; using the local state file (if git over SSH is refused, try: ssh -T git@github.com; GitHub incidents answer with 'Permission denied (publickey)' too)" >&2
  state=$(cat "$dir/.agent-team/state.md" 2>/dev/null || true)
fi
last=$(printf '%s\n' "$state" | sed -n 's/^Shift: *\([0-9][0-9]*\).*/\1/p' | head -1)
[ -n "$last" ] || echo "no Shift: line in the state file; this will be shift 1 (set the line in .agent-team/state.md if the project has had shifts before)" >&2
n=$(( ${last:-0} + 1 ))
title="$project shift $n"
# An untrusted folder makes the session wait on a local keypress; say so instead of starting.
# A plain folder is trusted if it or any parent has an accepted trust dialog; a git repository
# is asked again at its own root (seen on the agent Mac, 2026-11-04, Claude Code 2.x: an empty
# plain folder under a trusted parent got no prompt, an empty git repo under the same parent did).
# Taking that as "a repository is keyed by its root" for any folder inside one is a generalisation
# nobody has tested; it errs towards refusing, which only costs a run of claude at the Mac.
top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)
trusted=$(python3 -I -c 'import json,sys,os
d=json.load(open(sys.argv[1])).get("projects",{}); p=sys.argv[2]; top=sys.argv[3]
if top:
    print("True" if d.get(top,{}).get("hasTrustDialogAccepted") else "False"); sys.exit()
while True:
    if d.get(p,{}).get("hasTrustDialogAccepted"): print("True"); break
    q=os.path.dirname(p)
    if q==p: print("False"); break
    p=q' "$HOME/.claude.json" "$dir" "$top" 2>/dev/null || echo unknown)
if [ "$trusted" = "False" ]; then
  echo "claude has not been told to trust $dir yet: open claude in that folder once at the Mac and accept the trust prompt, then run this again" >&2; exit 1
fi
tmux_name=$(printf '%s' "$title" | tr -c 'A-Za-z0-9\n' '-')
if tmux has-session -t "=$tmux_name" 2>/dev/null; then echo "a tmux session named $tmux_name already exists" >&2; exit 1; fi
# The project's tmux sessions: every one tmux lists whose name is "<project>-shift-<N>" or "<project>-setup", or that
# carries the option @agent_team_project this script sets at creation (0.4.62), however far back. The search once went
# ten shifts back and only closed by opt-in or when the owner had archived a session in the app, and cleanup ran only
# when the same project started again: eighteen ended sessions were open on one machine after a month, 350 to 520 MB
# each with compressed memory, 7.9 GB in all, and each had used hours of CPU (2026-12-28). The owner's rule since
# then: only the newest session per project stays open.
# The current session by name only when the pane is known: without TMUX_PANE, display-message answers for the
# most recently created session, which would be the wrong one (the ancestry check below needs neither).
cur=""; [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] && cur=$(tmux display-message -p -t "$TMUX_PANE" '#S' 2>/dev/null || true)
own=""   # set when the script runs inside the ended previous shift's own session (a successor start)
# The session this script runs in, found without the environment too: one of its panes' processes is an ancestor
# of this one (a Bash tool that did not pass TMUX on would otherwise let the script close the session around it).
# Every pane of the session counts, not only the current window's: the owner may have attached and opened another.
own_session() {  # $1 = tmux session name
  local pids p; pids=$(tmux list-panes -s -t "=$1" -F '#{pane_pid}' 2>/dev/null | tr '\n' ' ') || return 1
  [ -n "$(printf '%s' "$pids" | tr -d ' ')" ] || return 1
  p=$$; while [ "$p" -gt 1 ]; do
    case " $pids " in *" $p "*) return 0 ;; esac
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); case "$p" in ''|*[!0-9]*) return 1 ;; esac
  done
  return 1
}
project_tmux=$(printf '%s' "$project" | tr -c 'A-Za-z0-9\n' '-')
project_sessions() {   # the project's sessions tmux has, one per line; the new one is not among them yet
  local s o   # the option comes with the listing (set-option and show-option take a bare name as target, not `=name`: tmux 3.4)
  # The option first and a separator that is not whitespace (read strips leading blanks, and an unset option is empty):
  # the value never holds '|' (it is made of [A-Za-z0-9-] below), a foreign name may hold anything.
  tmux list-sessions -F '#{@agent_team_project}|#S' 2>/dev/null | while IFS='|' read -r o s; do
    if printf '%s' "$s" | grep -Eqx "${project_tmux}-(shift-[0-9]+|setup)"; then echo "$s"
    elif [ "$o" = "$project_tmux" ]; then echo "$s"; fi
  done
}
session_shift() {   # $1 = session name: its shift number from the name, else from its option, else empty (a setup session)
  local k; k=${1##*-}
  case "$k" in ''|*[!0-9]*) k=$(tmux show-option -qv -t "$1" @agent_team_shift 2>/dev/null || true); case "$k" in ''|*[!0-9]*) k="" ;; esac ;; esac
  printf '%s' "$k"
}
prev=$(( n - 1 ))
prev_ended=$(printf '%s\n' "$state" | grep -c "^Shift: *$prev ended" || true)
# While the state file shows the previous shift started and not ended, nothing is closed and nothing starts if
# any session of this project is alive: the running shift may live in a session named for an older one (a
# session that opened the next shift inside itself, as the first project's shift 11 did in shift 10's session). With no
# session alive, the previous shift died without ending, the normal failure, and the start goes ahead.
alive=$(project_sessions | tr '\n' ' '); alive="${alive% }"; [ -n "$alive" ] && alive=" $alive"
if [ "$prev" -gt 0 ] && [ "${prev_ended:-0}" -eq 0 ] && [ -n "$alive" ]; then
  for k_name in $alive; do
    if [ "$k_name" = "$cur" ] || own_session "$k_name"; then
      echo "this is shift $prev's own session and the state file on origin/main does not show it ended: merge the state file with 'Shift: $prev ended' first, then start the successor" >&2; exit 1
    fi
  done
  echo "shift $prev is still running (the state file on origin/main shows it started, not ended) and these tmux sessions are alive:$alive; end it first with 'end the shift' there (tmux attach -t <name>), or, if a session is a leftover of an ended shift, tmux kill-session -t <name>" >&2; exit 1
fi
ended_sessions=""
for k_name in $alive; do
  if [ "$k_name" = "$cur" ] || own_session "$k_name"; then own="$k_name"; else ended_sessions="$ended_sessions $k_name"; fi
done
[ -z "$own" ] || echo "${own##*-} is this script's own session (the ended shift starting this one)"
# Whether an ended session can be closed without loss, or why not: its shift number is not below this start's (the
# state file went backward, so that session may run a shift); a client is attached to it (the owner is looking); its
# screen changes within a second (a turn may be running: claude redraws while it works, and a thinking claude has no
# child process to show for it); or a process other than claude itself and its MCP servers still runs in a pane (a
# builder's command, a wait). The state file says nothing about shifts before the previous one, so an older shift's
# session counts as ended by the later shifts; the previous shift's was checked above. The limit: a turn that
# prints nothing for a second and runs nothing is not seen; a Remote Control chat from the app shows no tmux client.
# For the script's own session only the clients count: the script itself runs in it and prints into it. Empty output
# means closeable.
keep_reason() {   # $1 = session name, $2 = "own" for the session this script runs in
  local clients pids p d cmd kids q pstab k shot1 shot2
  k=$(session_shift "$1"); [ -z "$k" ] || [ "$k" -lt "$n" ] || { echo "its shift number $k is not below this start's $n (the state file went backward?)"; return 0; }
  clients=$(tmux list-clients -t "=$1" -F '#{client_name}' 2>/dev/null | tr '\n' ' ')
  [ -z "$(printf '%s' "$clients" | tr -d ' ')" ] || { echo "a client is attached ($clients)"; return 0; }
  [ "${2:-}" = own ] && return 0
  shot1=$(tmux capture-pane -p -t "=$1:" 2>/dev/null || true); sleep 1; shot2=$(tmux capture-pane -p -t "=$1:" 2>/dev/null || true)
  [ "$shot1" = "$shot2" ] || { echo "its screen is changing (a turn may be running)"; return 0; }
  pids=$(tmux list-panes -s -t "=$1" -F '#{pane_pid}' 2>/dev/null | tr '\n' ' ')
  pstab=$(mktemp "${TMPDIR:-/tmp}/shift-start-ps.XXXXXX") || return 0
  ps -axo pid=,ppid=,command= > "$pstab" 2>/dev/null || true
  for p in $pids; do
    q="$p"
    while [ -n "$q" ]; do
      d=${q%% *}; q=${q#"$d"}; q=${q# }
      kids=$(awk -v P="$d" '$2 == P {print $1}' "$pstab" | tr '\n' ' ')
      for k in $kids; do
        cmd=$(awk -v P="$k" '$1 == P {$1=""; $2=""; sub(/^ +/, ""); print; exit}' "$pstab")
        case "$cmd" in claude\ *|claude|*/claude\ *|*/claude) ;;   # the session's claude itself
          *) session_helper "$cmd" || { echo "a process still runs in it: ${cmd:0:60}"; rm -f "$pstab"; return 0; } ;;
        esac
        q="$q $k"
      done
    done
  done
  rm -f "$pstab"; return 0
}
# The session's own helpers, which are not work in progress: MCP servers and git's file monitor. An MCP server is known
# by the name of its executable or script, not by its arguments or by the folders it sits in: in the command line up to
# its first option, the last path component of the first or second word (the executable, and an interpreter's script or
# the second half of a path with one space) holds "mcp" in any case (the Mac's ended sessions each had `/Applications/Hopper Disassembler.app/Contents/MacOS/
# HopperMCPServer`, a path with a space and no arguments, which a word-boundary match on "mcp" missed and so kept every
# session, 2026-12-31), or one of those two words holds the protocol's package scope, `@modelcontextprotocol/`. A build whose
# arguments mention a folder named mcp-something, a copy out of one, or a script that lives in one is work and keeps its
# session (the owner's concern on a broader match, 2026-12-31). Claude Code's `sh -c exec 3<&0; …` wrapper is looked
# through; `git fsmonitor--daemon run` is matched wherever it stands. A server started as `npm exec -y
# @modelcontextprotocol/…` or `python3 -m mcp_x` has its name after an option and is not recognised: the session is
# kept, the fail-safe side.
session_helper() {   # $1 = a command line; exit 0 when it is a helper
  local c="$1" head w n
  case "$c" in *fsmonitor--daemon*) return 0 ;; esac
  c=${c#/bin/sh -c }; c=${c#sh -c }; c=${c#exec 3<&0; }
  head=${c%% -*}
  # The first two words of the head, split on blanks only: globbing is off for the loop, since a command line can hold
  # `*` and an expansion against the current directory would judge its files instead (bash 3.2 has no `local -`).
  # The protocol's package scope, `@modelcontextprotocol/`, is tested on the same two words and in that exact shape: in
  # an argument (`git clone …/modelcontextprotocol/python-sdk`) or a file's name (`less modelcontextprotocol-notes.md`)
  # it is work (review 90, round 4, and the table test's first run).
  set -f
  # shellcheck disable=SC2086
  n=0; for w in $head; do n=$((n + 1)); [ "$n" -le 2 ] || break
    case "$w" in *@[Mm]odel[Cc]ontext[Pp]rotocol/*) set +f; return 0 ;; esac
    case "${w##*/}" in *[Mm][Cc][Pp]*) set +f; return 0 ;; esac; done
  set +f; return 1
}
# How to reopen a closed session: its Claude Code session id, from the transcript folder of the project's path,
# the file that carries the shift's start line (best effort; the folder is named when no file matches).
reopen_hint() {   # $1 = session name
  local enc k title f id matches
  enc=$(printf '%s' "$(cd "$dir" && pwd -P)" | tr -c 'A-Za-z0-9\n' '-')
  k=$(session_shift "$1"); if [ -n "$k" ]; then title="$project shift $k"; else title="$project ${1##*-}"; fi
  f=""; if [ -n "$k" ]; then   # the newest file carrying the line: an older transcript may quote it. No xargs: BSD's lacks -r and
    # GNU's runs ls once on empty input, listing the current directory. The paths split safely: the folder name and the
    # file names are alphanumeric by construction, and $HOME is the owner's.
    # shellcheck disable=SC2046
    matches=$(grep -l -m1 -- "$title started" "$HOME/.claude/projects/$enc/"*.jsonl 2>/dev/null || true)
    [ -z "$matches" ] || f=$(ls -t $matches 2>/dev/null | head -1)
  fi
  id=""; [ -n "$f" ] && id=$(basename "$f" .jsonl)
  echo "  to reopen it, in $dir inside tmux: claude --resume ${id:-<its session id, a file name in ~/.claude/projects/$enc/>} --remote-control \"$title\" --model $model --permission-mode $mode"
}
list_leftovers "$dir"
# Started from inside a Claude Code session (an ending shift starting its successor), the environment carries
# that session's state (CLAUDECODE, CLAUDE_CODE_ENTRYPOINT, CLAUDE_PID, the session id and messaging socket, …),
# and the tmux server hands new sessions its own global environment too, which is a session's when the server
# was first started from one (seen on the Mac: a stale CLAUDE_PID reaching the new session's children). The
# known state names are cleared always. Every other CLAUDE* name that the owner's login shell does not set is
# cleared too (the names change with Claude Code versions), the owner's configuration (CLAUDE_CONFIG_DIR,
# CLAUDE_CODE_USE_BEDROCK, …) being what the login shell sets: from the server's environment always, from this
# environment only inside a session (from a terminal it is the owner's shell). When the login shell cannot be
# asked (it fails under env -i, or is not sh-like), only the known names go. Configuration the login shell does
# not set (launchctl setenv, the GUI login environment) is read as state and cleared; put it in the shell's files.
session_names="CLAUDECODE CLAUDE_CODE_ENTRYPOINT CLAUDE_PID CLAUDE_CODE_SESSION_ID CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_WORKER_EPOCH CLAUDE_CODE_SESSION_ATTENDED CLAUDE_EFFORT"
claude_names() { sed -n 's/^\(CLAUDE[A-Z0-9_]*\)=.*/\1/p' | sort -u | tr '\n' ' '; }
unset_names="$session_names"
# The probe's answer counts only when the command itself ran, shown by a sentinel: a profile that hands off to
# another shell (`exec zsh`, `exec fish`) exits 0 having printed nothing, and an empty answer would read as "the
# owner sets nothing".
login_env=""; login_ok=""
if login_env=$(env -i HOME="$HOME" USER="${USER:-}" LOGNAME="${LOGNAME:-}" PATH="$PATH" TERM=dumb "${SHELL:-/bin/sh}" -lic 'echo __shift_start_env__; env' 2>/dev/null </dev/null) \
   && printf '%s\n' "$login_env" | grep -qx '__shift_start_env__'; then login_ok=1; fi
if [ -n "$login_ok" ]; then
  owner_names=$(printf '%s\n' "$login_env" | claude_names)
  if [ -n "${CLAUDECODE:-}" ] || [ -n "$own" ]; then found=$( { env; tmux show-environment -g 2>/dev/null; } | claude_names ); else found=$(tmux show-environment -g 2>/dev/null | claude_names); fi
  # A known name the owner's shell sets on purpose (CLAUDE_EFFORT) is configuration too and stays.
  unset_names=""; for v in $session_names $found; do
    case " $owner_names " in *" $v "*) ;; *) unset_names="$unset_names $v" ;; esac
  done
fi
unset_args=""; for v in $(printf '%s\n' $unset_names | sort -u); do unset_args="$unset_args -u $v"; done
# A successor is told so: the shift skill counts chained starts against CLAUDE.md's `Shifts chain: max N`;
# --not-chained is for a start the owner asked for in the ended session, which counts as a person's start.
first_message="/agent-team:shift"; [ -n "$own" ] && [ -z "$not_chained" ] && first_message="/agent-team:shift chained"
# shellcheck disable=SC2086
tmux new-session -d -s "$tmux_name" -c "$dir" \
  env $unset_args claude --remote-control "$title" --model "$model" --permission-mode "$mode" "$first_message"
# How later starts find the session whatever its name (bare name as the target: tmux 3.4 refuses `=name` for options).
tmux set-option -t "$tmux_name" @agent_team_project "$project_tmux" && tmux set-option -t "$tmux_name" @agent_team_shift "$n" \
  || echo "note: could not set the tmux options that mark the session as this project's shift $n; later starts find it by its name" >&2
# A live tmux session is not a started shift: wait for the skill's first line on screen. The skill
# pulls main first, so a slow or degraded GitHub delays that line by minutes; wait up to ten.
began=""; waited=0; limit=600; t0=$(date +%s); stamp=$(mktemp "${TMPDIR:-/tmp}/shift-start-stamp.XXXXXX")
trap '[ -n "$scratch_git" ] && rm -rf "$scratch_git"; rm -f "$stamp"' EXIT
echo "waiting for \"$title\" to report its start (up to $((limit / 60)) min; Ctrl-C stops the wait, not the session)"
while [ "$waited" -lt "$limit" ]; do
  sleep 3; waited=$(( $(date +%s) - t0 ))
  tmux has-session -t "=$tmux_name" 2>/dev/null || break
  # capture-pane takes a pane target, so the session name needs its trailing colon (has-session does not).
  if tmux capture-pane -p -S - -t "=$tmux_name:" 2>/dev/null | grep -q "shift $n started"; then began=1; break; fi
  if [ $((waited / 15)) -gt "${last_fetch_slot:-0}" ]; then last_fetch_slot=$((waited / 15)); shift_began "$n" "$dir" "$stamp" && { began=1; break; }; fi
  if [ $((waited / 30)) -gt "${last_note_slot:-0}" ]; then last_note_slot=$((waited / 30)); echo "  still waiting (${waited} s); to look: tmux attach -t $tmux_name"; fi
done
if [ -n "$began" ]; then
  # The plugin the new session loads: the newest installed copy, or this script's own when none is installed.
  pv=$(find "$HOME/.claude/plugins/cache" -type f -path '*/agent-team/*/.claude-plugin/plugin.json' 2>/dev/null \
    | awk -F/ '{v=$(NF-2); split(v,a,"."); printf "%09d%09d%09d %s\n", a[1],a[2],a[3], v}' | sort | tail -1 | cut -d' ' -f2)
  [ -n "$pv" ] || pv=$("$(dirname "$0")/agentlock" version 2>/dev/null) || pv=""
  echo "started \"$title\" after ${waited} s in tmux session $tmux_name (model $model, mode $mode, plugin ${pv:-unknown}); it appears in the Claude app under that name"
  echo "to watch it here: tmux attach -t $tmux_name   (detach with Ctrl-b d)"
  # Only the newest session per project stays open (an idle claude keeps 350 to 520 MB with compressed memory and a
  # Remote Control connection, and uses CPU; eighteen of them once filled a 16 GB machine): now that the new shift
  # runs, the project's other ended sessions are closed, each with how to reopen it, unless a client is attached or a
  # process still runs in it. The session this script runs in closes after a delay that leaves room for the ending
  # shift's last report, in the tmux server, detached from this script. --keep-ended lists them and closes none.
  if [ -n "$keep_ended" ]; then
    [ -z "$ended_sessions$own" ] || echo "ended sessions left open (--keep-ended):$ended_sessions${own:+ $own}; tmux kill-session -t '=<name>' closes one"
  else
    for k_name in $ended_sessions; do
      reason=$(keep_reason "$k_name")
      if [ -n "$reason" ]; then echo "kept the ended session $k_name: $reason"
      elif tmux kill-session -t "=$k_name"; then echo "closed the ended session $k_name (the newest session of a project is the one kept)"; reopen_hint "$k_name"
      else echo "could not close the ended session $k_name" >&2; fi
    done
    if [ -n "$own" ]; then
      reason=$(keep_reason "$own" own)
      if [ -n "$reason" ]; then echo "kept this script's own session $own: $reason"
      else
        # At fire time the checks run again: the owner may have opened the ended chat meanwhile (a client attached, or
        # the screen changing within a second); then the session stays, and the next start of the project looks again.
        later="sleep $(( close_after * 60 )); if [ -z \"\$(tmux list-clients -t '=$own' 2>/dev/null)\" ]; then a=\$(tmux capture-pane -p -t '=$own:' 2>/dev/null); sleep 1; b=\$(tmux capture-pane -p -t '=$own:' 2>/dev/null); [ \"\$a\" = \"\$b\" ] && tmux kill-session -t '=$own'; fi"
        if tmux run-shell -b "$later" 2>/dev/null; then
          echo "the ended session $own closes in $close_after min unless someone is in it by then (tmux run-shell, detached from this script)"; reopen_hint "$own"
        fi
      fi
    fi
  fi
elif tmux has-session -t "=$tmux_name" 2>/dev/null; then
  echo "the session is up but the state file does not show shift $n started after $((limit / 60)) min: look with  tmux attach -t $tmux_name  (it may be waiting on a trust or permission prompt, the slash command may not have been taken as the first message (then type /agent-team:shift there), or the first housekeeping merge is slow: check again with  shift-start.sh --began $n \"$dir\")" >&2
  exit 2
else
  echo "the session exited after ${waited} s; run it in the foreground to see why:" >&2
  echo "  cd \"$dir\" && claude --remote-control \"$title\" --model $model --permission-mode $mode \"/agent-team:shift\"" >&2
  exit 1
fi
