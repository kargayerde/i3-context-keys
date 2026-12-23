#!/usr/bin/env bash
# Checks what rules see in real programs: Neovim, git, zellij, kitty, WezTerm and i3.
# Everything runs in a temporary home folder and on a private X server.
#
# Usage:  bash tests/apps.test.sh

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
context_keys=$here/../i3-context-keys.sh
passed=0 failed=0

command -v script >/dev/null || { echo "skip  (needs script)"; exit 0; }

work=$(mktemp -d)
pids=()
cleanup() {
  exec 2>/dev/null
  [[ -d $work/run/zellij ]] && zellij kill-all-sessions -y >/dev/null
  if (( ${#pids[@]} )); then
    kill "${pids[@]}"
    sleep 0.3
    kill -KILL "${pids[@]}"
  fi
  wait
  rm -rf "$work"
}
trap cleanup EXIT

mkdir -m 700 "$work/run" "$work/home" "$work/folder"
export HOME=$work/home XDG_RUNTIME_DIR=$work/run XDG_CONFIG_HOME=$work/home/.config
export XDG_STATE_HOME=$work/home XDG_DATA_HOME=$work/home XDG_CACHE_HOME=$work/home SHELL=/bin/bash
unset TMUX TMUX_PANE WAYLAND_DISPLAY I3SOCK SWAYSOCK WINDOWID NVIM ZELLIJ ZELLIJ_SESSION_NAME ZELLIJ_PANE_ID
unset KITTY_LISTEN_ON KITTY_WINDOW_ID WEZTERM_UNIX_SOCKET WEZTERM_PANE

mkfifo "$work/idle"
exec 9<>"$work/idle"

# terminal COMMAND — runs it in a terminal of its own, TERMINAL = the process that owns it.
# What is written to $work/keys is typed there.
terminal() {
  rm -f "$work/keys"; mkfifo "$work/keys"
  exec 8<>"$work/keys"
  TERM=xterm-256color script -qfc "stty rows 40 cols 120; $1" /dev/null <&8 >/dev/null 2>&1 9>&- &
  TERMINAL=$!
  pids+=("$TERMINAL")
}

fake_window() {
  CONTEXT_KEYS_FAKE=1 CONTEXT_KEYS_FAKE_CLASS=xterm CONTEXT_KEYS_FAKE_PID=$TERMINAL \
    bash "$context_keys" --no-notify -x "$@" 2>&1
}
real_window() { bash "$context_keys" --no-notify -x "$@" 2>&1; }

# wins NAME WINDOW RULE_NUMBER RULES...
wins() {
  local name=$1 window=$2 want=$3 got='' _; shift 3
  for _ in {1..50}; do
    got=$("$window" "$@")
    if [[ $got == *"match:     rule $want "* ]]; then (( ++passed )); return 0; fi
    sleep 0.1
  done
  (( ++failed ))
  printf '  FAIL  %s (want rule %s)\n' "$name" "$want"
  printf '%s\n' "$got" | sed 's/^/        /'
}

wait_for() {
  local _
  for _ in {1..100}; do "$@" && return 0; sleep 0.1; done
  echo "FAIL  timed out: $*"
  exit 1
}

has_recent_nvim() { [[ $(nvim --version 2>/dev/null) =~ ^NVIM\ v(0\.(9|[1-9][0-9])|[1-9]) ]]; }

echo "arguments and folder"
ln -s "$(command -v bash)" "$work/ssh"
terminal "cd '$work/folder'; exec '$work/ssh' -c 'read -r _' prod-1"
wins "args"               fake_window 1 'ssh&args~prod:a *:b'
wins "args of another"    fake_window 2 'ssh&args~staging:a *:b'
wins "cwd"                fake_window 1 "cwd=$work/folder:a *:b"
wins "cwd below home"     fake_window 2 'cwd=~/*:a *:b'

echo "programs started by others"
if command -v git >/dev/null && has_recent_nvim; then
  git init -q "$work/folder"
  printf x >"$work/folder/x"
  git -C "$work/folder" add x
  terminal "cd '$work/folder'; GIT_EDITOR='nvim --clean' git -c user.name=a -c user.email=a@b commit"
  wins "editor of git commit"   fake_window 1 'cmd=nvim:a *:b'
  wins "git is still seen"      fake_window 1 'cmd=git:a *:b'
  wins "its mode"               fake_window 1 'cmd=git&mode=normal:a *:b'
else
  echo "  skip  (needs Neovim 0.9 and git)"
fi
if command -v less >/dev/null; then
  terminal "seq 1000 | less"
  wins "end of a pipe"          fake_window 1 'cmd=less:a *:b'
  terminal "bash -c 'less /etc/passwd; true'"
  wins "started by a script"    fake_window 1 'cmd=less:a *:b'
else
  echo "  skip  (needs less)"
fi

echo "Neovim mode"
if has_recent_nvim; then
  modes=(mode=normal:a mode=insert:b mode=visual:c mode=command:d '*:e')
  terminal "exec nvim --clean '$work/file'"
  wins "normal"   fake_window 1 "${modes[@]}"
  printf i >&8
  wins "insert"   fake_window 2 "${modes[@]}"
  printf 'text\033' >&8
  wins "and back" fake_window 1 "${modes[@]}"
  printf V >&8
  wins "visual"   fake_window 3 "${modes[@]}"
  printf '\033' >&8
  sleep 0.3
  printf : >&8
  wins "command"  fake_window 4 "${modes[@]}"
else
  echo "  skip  (needs Neovim 0.9)"
fi

echo "zellij"
if command -v zellij >/dev/null; then
  mkdir -p "$XDG_CONFIG_HOME/zellij"
  printf 'show_startup_tips false\nshow_release_notes false\n' >"$XDG_CONFIG_HOME/zellij/config.kdl"
  for name in top less; do ln -s "$(command -v bash)" "$work/$name"; done
  pane() { zellij --session "$1" action new-pane -- "$work/$2" -c 'read -r _' >/dev/null; }
  has_session() { [[ $(zellij list-sessions -n 2>/dev/null) == *"$1 "* ]]; }
  rules=(cmd=top:a cmd=less:b cmd=bash:c '*:d')
  terminal "zellij --session one"; one=$TERMINAL
  wait_for has_session one
  wins "shell"                    fake_window 3 "${rules[@]}"
  pane one top
  wins "new pane"                 fake_window 1 "${rules[@]}"
  wins "zellij itself"            fake_window 1 'proc=zellij:a *:b'
  terminal "zellij --session two"; two=$TERMINAL
  wait_for has_session two
  sleep 1
  pane two less
  if command -v ss >/dev/null; then
    wins "second session"         fake_window 2 "${rules[@]}"
    TERMINAL=$one
    wins "first keeps its own"    fake_window 1 "${rules[@]}"
  else
    wins "two sessions, no ss"    fake_window 4 "${rules[@]}"
  fi
  zellij --session one action focus-previous-pane
  TERMINAL=$one
  wins "focus moved to the shell" fake_window 3 "${rules[@]}"
  zellij kill-all-sessions -y >/dev/null 2>&1
  kill "$one" "$two" 2>/dev/null
else
  echo "  skip  (needs zellij)"
fi

finish() {
  echo
  printf '%d passed, %d failed\n' "$passed" "$failed"
  exit "$(( failed > 0 ))"
}

for tool in Xvfb i3 i3-msg xev xdotool xprop; do
  command -v "$tool" >/dev/null || { echo "skip  (needs $tool)"; finish; }
done

mkfifo "$work/display"
Xvfb -displayfd 3 -screen 0 800x600x24 +extension GLX 3>"$work/display" >/dev/null 2>&1 &
pids+=($!)
read -r display <"$work/display"
export DISPLAY=:$display LIBGL_ALWAYS_SOFTWARE=1
printf '# i3 config file (v4)\nfont pango:monospace 8\n' >"$work/i3.conf"
i3 -c "$work/i3.conf" >/dev/null 2>&1 &
pids+=($!)
i3_is_ready() { i3-msg -t get_version >/dev/null 2>&1; }
wait_for i3_is_ready
has_focus() { [[ $(xprop -id "$(xdotool getactivewindow 2>/dev/null)" WM_CLASS 2>/dev/null) == *"$1"* ]]; }

echo "i3"
i3-msg -q 'workspace "2: wéb, \"mail\""'
xev >/dev/null 2>&1 &
pids+=($!)
named_xev() { [[ $(xdotool getactivewindow getwindowname 2>/dev/null) == 'Event Tester' ]]; }
wait_for named_xev
wins "workspace"          real_window 1 'workspace=2*:a *:b'
wins "its whole name"     real_window 1 'workspace="2: wéb, *mail*":a *:b'
wins "not floating"       real_window 2 'floating=yes:a floating=no:b'
i3-msg -q floating enable
wins "floating"           real_window 1 'floating=yes:a floating=no:b'
xdotool set_window --name 'Issues - https://github.com/i3/i3/issues - Browser' "$(xdotool getactivewindow)"
wins "url"                real_window 1 'url="https://github.com/*/issues":a *:b'
i3-msg -q workspace empty
wins "empty workspace"    real_window 1 'workspace=empty:a *:b'

tabs_rules=(cmd=top:a cmd=less:b '*:c')
for name in top less; do ln -sf "$(command -v bash)" "$work/$name"; done

echo "kitty"
if command -v kitty >/dev/null && command -v kitten >/dev/null && command -v jq >/dev/null; then
  kitty --config NONE -o allow_remote_control=socket-only -o "listen_on=unix:$work/run/kitty" \
    "$work/top" -c 'read -r _' >/dev/null 2>&1 &
  kitty=$!
  pids+=("$kitty")
  wait_for has_focus kitty
  remote() { kitten @ --to "unix:$work/run/kitty-$kitty" "$@" >/dev/null 2>&1; }
  wait_for remote ls
  remote launch --type=tab "$work/less" -c 'read -r _'
  wins "new tab"          real_window 2 "${tabs_rules[@]}"
  remote focus-tab --match index:0
  wins "first tab"        real_window 1 "${tabs_rules[@]}"
  remote launch --type=window "$work/less" -c 'read -r _'
  wins "new split"        real_window 2 "${tabs_rules[@]}"
  remote set-tab-title x
  kill "$kitty"; wait "$kitty" 2>/dev/null
  kitty --config NONE "$work/top" -c 'read -r _' >/dev/null 2>&1 &
  pids+=($!)
  wait_for has_focus kitty
  wins "one tab, no remote control" real_window 1 "${tabs_rules[@]}"
  kill "$!"; wait "$!" 2>/dev/null
else
  echo "  skip  (needs kitty and jq)"
fi

echo "WezTerm"
if command -v wezterm >/dev/null && command -v jq >/dev/null; then
  wezterm -n start --always-new-process -- "$work/top" -c 'read -r _' >/dev/null 2>&1 &
  pids+=($!)
  wait_for has_focus wezterm
  find_socket() { sockets=("$work/run/wezterm/gui-sock-"*); [[ -S ${sockets[0]} ]]; }
  wait_for find_socket
  remote() { WEZTERM_UNIX_SOCKET=${sockets[0]} wezterm cli "$@" >/dev/null 2>&1; }
  wait_for remote list
  remote spawn --pane-id 0 -- "$work/less" -c 'read -r _'
  wins "new tab"          real_window 2 "${tabs_rules[@]}"
  remote activate-tab --pane-id 0 --tab-index 0
  wins "first tab"        real_window 1 "${tabs_rules[@]}"
  remote split-pane --pane-id 0 -- "$work/less" -c 'read -r _'
  wins "new split"        real_window 2 "${tabs_rules[@]}"
  remote activate-pane --pane-id 0
  wins "back to the first" real_window 1 "${tabs_rules[@]}"
else
  echo "  skip  (needs wezterm and jq)"
fi
finish
