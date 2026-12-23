#!/usr/bin/env bash
# tmux.test.sh — does i3-context-keys.sh see the program in the active tmux pane?
#
# Runs real tmux clients on private sockets. Window names, pane titles and the terminal title
# are set to misleading values, so a test only passes when the process itself was found.
# Never sends keys to a window and never touches your own tmux server.
#
# Usage:  bash tests/tmux.test.sh [-v]

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
context_keys="$here/../i3-context-keys.sh"
verbose=0; [[ ${1:-} == -v ]] && verbose=1
pass=0 fail=0

for tool in tmux script; do
  command -v "$tool" >/dev/null || { echo "skip  (needs $tool)"; exit 0; }
done

unset TMUX TMUX_PANE
work=$(mktemp -d)
sock="context-keys-tmux-$$"
clients=()

cleanup() {
  exec 2>/dev/null
  tmux -L "$sock" kill-server 2>/dev/null
  tmux -S "$work/path.sock" kill-server 2>/dev/null
  # An old script(1) ignores a plain kill once its command has ended.
  if (( ${#clients[@]} )); then
    kill "${clients[@]}" 2>/dev/null
    sleep 0.3
    kill -KILL "${clients[@]}" 2>/dev/null
  fi
  wait 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

# Stand-ins with real process names: bash under another name, blocked on a builtin read.
for name in nvim htop less; do ln -s "$(command -v bash)" "$work/$name"; done
run() { printf "exec '%s/%s' -c 'read -r _'" "$work" "$1"; }

mkfifo "$work/stdin"
exec 9<>"$work/stdin"

t() { tmux -L "$sock" "$@"; }

# attach COMMAND — run a tmux client in its own terminal, CLIENT = its process id
attach() {
  TERM=xterm-256color script -qfc "$1" /dev/null <&9 >/dev/null 2>&1 &
  CLIENT=$!
  clients+=("$CLIENT")
}

# context PID [RULES...] — what the rules see for a window owned by PID
context() {
  local pid=$1; shift
  CONTEXT_KEYS_FAKE=1 CONTEXT_KEYS_FAKE_CLASS=xterm CONTEXT_KEYS_FAKE_TITLE=${TITLE-} CONTEXT_KEYS_FAKE_PID=$pid \
    bash "$context_keys" --no-notify -x "$@" 2>&1
}

# sees NAME PID PROGRAM — cmd is exactly PROGRAM, and a cmd= rule for it wins
sees() {
  local name=$1 pid=$2 want=$3 got='' i
  for (( i = 0; i < 30; i++ )); do
    got=$(context "$pid" "cmd=$want:a *:b")
    if [[ $got == *"cmd:       $want"$'\n'* && $got == *'match:     rule 1 '* ]]; then
      (( ++pass )); (( verbose )) && printf '  ok    %s\n' "$name"
      return 0
    fi
    sleep 0.1
  done
  (( ++fail ))
  printf '  FAIL  %s (want cmd: %s)\n' "$name" "$want"
  printf '%s\n' "$got" | sed 's/^/        /'
}

TITLE='htop - less - zsh'

echo "windows"
t -f /dev/null new-session -d -s main -n htop -x 120 -y 40 "$(run nvim)"
t set -g allow-rename off
t set -g automatic-rename off
attach "tmux -L $sock attach -t main"; main=$CLIENT
sees "window named after another program" "$main" nvim
t select-pane -t main:htop -T less
sees "pane titled after another program" "$main" nvim
t new-window -t main: -n nvim "$(run less)"
sees "new window called nvim runs less" "$main" less
t new-window -t main: -n nvim "$(run htop)"
sees "second window with the same name" "$main" htop
t new-window -t main: -n 'a b: "c" | $x' "$(run nvim)"
sees "window name with spaces and symbols" "$main" nvim
t select-window -t main:1
sees "switch window" "$main" less
t new-window -d -t main: -n background "$(run nvim)"
sees "window opened in the background is ignored" "$main" less

echo "panes"
t new-window -t main: -n panes "$(run nvim)"
sees "one pane" "$main" nvim
t split-window -h -t main:panes "$(run htop)"
t split-window -v -t main:panes "$(run less)"
sees "newest of three panes is active" "$main" less
t select-pane -t main:panes.0
sees "select pane 0" "$main" nvim
t select-pane -t main:panes.1
sees "select pane 1" "$main" htop
for i in 0 1 2; do t select-pane -t "main:panes.$i" -T same; done
t select-pane -t main:panes.0
sees "all panes share one title" "$main" nvim
t resize-pane -Z -t main:panes.0
sees "zoomed pane" "$main" nvim
t resize-pane -Z -t main:panes.0
t swap-pane -d -s main:panes.0 -t main:panes.2
sees "focused pane moved to another position" "$main" nvim
t select-pane -t main:panes.1
t kill-pane -t main:panes.1
t select-pane -t main:panes.0
sees "after closing a pane" "$main" less

echo "shell inside a pane"
t new-window -t main: -n shell "exec bash --norc --noprofile -i"
sees "prompt" "$main" bash
t send-keys -t main:shell "'$work/nvim' -c 'read -r _'" Enter
sees "program started from the prompt" "$main" nvim
t send-keys -t main:shell Enter
sees "back at the prompt" "$main" bash
t send-keys -t main:shell "sleep 60 &" Enter
sleep 0.3
sees "background job is not the program" "$main" bash
t send-keys -t main:shell "'$work/nvim' -c 'read -r _'" Enter
sees "program again" "$main" nvim
t send-keys -t main:shell C-z
sees "suspended with Ctrl+Z" "$main" bash

echo "several clients"
t new-session -d -s other -n nvim -x 120 -y 40 "$(run htop)"
attach "tmux -L $sock attach -t other"; other=$CLIENT
sees "second terminal, second session" "$other" htop
t select-window -t main:0
sees "first terminal keeps its own" "$main" nvim
t new-session -d -s grouped -t main
t select-window -t grouped:1
attach "tmux -L $sock attach -t grouped"; grouped=$CLIENT
sees "grouped session on another window" "$grouped" less
sees "and the original is unaffected" "$main" nvim
attach "bash -c 'tmux -L $sock attach -t other; true'"
sees "tmux started by a script" "$CLIENT" htop

echo "sockets"
tmux -S "$work/path.sock" -f /dev/null new-session -d -s main -n nvim "$(run less)"
attach "tmux -S $work/path.sock attach -t main"
sees "server on a socket path (-S)" "$CLIENT" less

# together COMMAND... — one process that owns a terminal per COMMAND, TOGETHER = its process id.
# A command can start with VAR=value settings. Terminal N reads what is written to $work/in.N.
together() {
  local i=0 command
  for command in "$@"; do
    rm -f "$work/in.$i"; mkfifo "$work/in.$i"; (( ++i ))
  done
  (
    i=0
    trap 'kill -KILL $(jobs -p) 2>/dev/null' EXIT TERM
    for command in "$@"; do
      env -u WINDOWID TERM=xterm-256color bash -c "$command" <>"$work/in.$i" >/dev/null 2>&1 &
      (( ++i ))
    done
    wait
  ) 2>/dev/null &
  TOGETHER=$!
  clients+=("$TOGETHER")
}
term() { printf 'exec script -qfc %q /dev/null' "$1"; }

# wins NAME PID RULE_NUMBER RULES... — that rule wins, whatever the title says
wins() {
  local name=$1 pid=$2 want=$3 got='' i title; shift 3
  for title in zsh nvim htop; do
    for (( i = 0; i < 30; i++ )); do
      got=$(TITLE=$title context "$pid" "$@")
      [[ $got == *"match:     rule $want "* ]] && continue 2
      sleep 0.1
    done
    (( ++fail ))
    printf '  FAIL  %s (title %s, want rule %s)\n' "$name" "$title" "$want"
    printf '%s\n' "$got" | sed 's/^/        /'
    return 0
  done
  (( ++pass )); (( verbose )) && printf '  ok    %s\n' "$name"
}
export CONTEXT_KEYS_FAKE_WINDOW=1001
rules=(cmd=nvim:a cmd=htop:b '*:c')

echo "one terminal process, several windows (WINDOWID)"
together "export WINDOWID=1001; $(term "$(run nvim)")" "export WINDOWID=0x3ea; $(term "$(run htop)")"
sleep 0.5
wins "first window" "$TOGETHER" 1 "${rules[@]}"
CONTEXT_KEYS_FAKE_WINDOW=1002 wins "second window, hex id" "$TOGETHER" 2 "${rules[@]}"
together "export WINDOWID=1001; $(term "tmux -L $sock attach -t main")" "export WINDOWID=1002; $(term "tmux -L $sock attach -t other")"
sleep 0.5
wins "tmux in the first window" "$TOGETHER" 1 "${rules[@]}"
CONTEXT_KEYS_FAKE_WINDOW=1002 wins "tmux in the second window" "$TOGETHER" 2 "${rules[@]}"

echo "several tabs in one window (tmux focus)"
if tmux -T focus -V >/dev/null 2>&1; then
  t set -g focus-events on
  together "$(term "tmux -L $sock -T focus attach -t main")" "$(term "tmux -L $sock -T focus attach -t other")"
  tabs=$TOGETHER
  sleep 1
  printf '\033[O' >"$work/in.0"
  wins "second tab has the focus" "$tabs" 2 "${rules[@]}"
  printf '\033[I' >"$work/in.0"; printf '\033[O' >"$work/in.1"
  wins "first tab has the focus" "$tabs" 1 "${rules[@]}"
  together "$(term "tmux -L $sock -T focus attach -t main")" "$(term "$(run htop)")"
  sleep 1
  wins "tmux tab focused, plain tab not" "$TOGETHER" 1 "${rules[@]}"
  printf '\033[O' >"$work/in.0"
  wins "plain tab focused, tmux tab not" "$TOGETHER" 2 "${rules[@]}"
else
  echo "  skip  (needs tmux 3.2)"
fi

echo "several tabs, focus unknown: only rules that hold for all"
together "$(term "$(run nvim)")" "$(term "$(run htop)")"
sleep 0.5
wins "neither program is guessed" "$TOGETHER" 3 "${rules[@]}"
wins "a negated rule is not guessed" "$TOGETHER" 2 'xterm&!cmd=nvim:a' '*:b'
wins "either program" "$TOGETHER" 1 'cmd=nvim|cmd=htop:a' '*:b'
wins "a rule on the window class" "$TOGETHER" 2 'nvim:a' 'xterm:b' '*:c'
together "$(term "$(run nvim)")" "$(term "$(run nvim)")"
sleep 0.5
wins "same program in both" "$TOGETHER" 1 "${rules[@]}"

echo "processes that end while they are read"
together "while :; do env true; done" "$(term "$(run nvim)")"
sleep 0.5
for _ in {1..20}; do
  got=$(context "$TOGETHER" "${rules[@]}")
  [[ $got == *'match:     rule 1 '* ]] || break
done
wins "20 times in a row" "$TOGETHER" "$([[ $got == *'match:     rule 1 '* ]] && echo 1 || echo failed)" "${rules[@]}"

echo "programs behind another terminal layer"
attach "script -qfc \"$(run nvim)\" /dev/null"
wins "program inside script (as with sudo)" "$CLIENT" 1 "${rules[@]}"
t new-window -t main: -n layer "exec script -qfc \"$(run htop)\" /dev/null"
wins "the same inside a tmux pane" "$main" 2 "${rules[@]}"
t new-window -t main: -n nested "exec env -u TMUX tmux -S '$work/path.sock' attach -t main"
wins "tmux inside tmux" "$main" 1 'cmd=less:a' '*:b'
t new-window -t main: -n loop "exec env -u TMUX tmux -L $sock attach -t main"
wins "tmux attached to itself ends" "$main" 1 'proc=tmux:a' '*:b'
t kill-window -t main:loop

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
