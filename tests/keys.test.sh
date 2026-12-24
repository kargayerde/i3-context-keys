#!/usr/bin/env bash
# Presses real i3 bindings on a private X server and checks which keys the focused window gets.
#
# Usage:  bash tests/keys.test.sh

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
context_keys=$here/../i3-context-keys.sh
passed=0 failed=0

for tool in cc Xvfb i3 xev xdotool xprop xinput xmodmap xset; do
  command -v "$tool" >/dev/null || { echo "skip  (needs $tool)"; exit 0; }
done

work=$(mktemp -d)
pids=()
cleanup() {
  (( ${#pids[@]} )) && kill "${pids[@]}" 2>/dev/null
  wait 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

if ! cc -o "$work/press-keys" "$here/press-keys.c" -lX11 -lXi -lXtst 2>/dev/null; then
  echo "skip  (needs the libXi and libXtst headers)"
  exit 0
fi

unset I3SOCK SWAYSOCK
export XDG_RUNTIME_DIR=$work

wait_for() {
  local _
  for _ in {1..50}; do "$@" && return 0; sleep 0.1; done
  echo "FAIL  timed out: $*"
  exit 1
}

mkfifo "$work/display"
Xvfb -displayfd 3 -screen 0 640x480x24 3>"$work/display" >/dev/null 2>&1 &
pids+=($!)
read -r display <"$work/display"
export DISPLAY=:$display

mkdir "$work/as-mouse"
cat >"$work/as-mouse/xinput" <<EOF
#!/bin/sh
'$(command -v xinput)' "\$@" | sed 's/Xvfb keyboard/Xvfb Gaming Mouse/'
EOF
chmod +x "$work/as-mouse/xinput"

cat >"$work/i3.conf" <<EOF
# i3 config file (v4)
font pango:monospace 8
set \$run exec --no-startup-id "bash '$context_keys' --no-notify
bindsym --release F9 \$run '*:ctrl-c'"
bindsym --release Mod4+Shift+F9 \$run '*:ctrl-c'"
bindsym --release Control+F9 \$run '*:ctrl-c'"
bindsym --release F7 \$run '*:type:Hi,Return'"
bindcode --release Mod1+Shift+87 \$run '*:ctrl-Tab'"
bindcode --release Mod2+Mod1+Shift+87 \$run '*:ctrl-Tab'"
bindcode --release Mod1+Shift+89 \$run '*:ctrl-b,sleep:50ms,n'"
bindcode --release Mod1+Shift+83 exec --no-startup-id "PATH='$work/as-mouse':\$PATH bash '$context_keys' --no-notify '*:ctrl-Tab'"
bindsym --release Mod4+F10 \$run '*:type:hi,Return'"
bindsym --release Mod4+F11 \$run --keep-modifiers '*:c'"
bindsym --release F12 \$run 'class=*:x *:y'"
EOF
i3 -c "$work/i3.conf" >"$work/i3.log" 2>&1 &
pids+=($!)
i3_is_ready() { [[ $(xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null) == *0x* ]]; }
wait_for i3_is_ready
stdbuf -oL xev -event keyboard >>"$work/xev.log" 2>&1 &
pids+=($!)
xev_has_focus() { [[ $(xdotool getactivewindow getwindowname 2>/dev/null) == 'Event Tester' ]]; }
wait_for xev_has_focus

# The keysym and modifier state of each key press, without the modifier keys themselves
received_keys() {
  awk '
    /^Key/ { press = /^KeyPress/ }
    press && match($0, /state 0x[0-9a-f]+/) {
      state = substr($0, RSTART + 6, RLENGTH - 6)
      match($0, /keysym 0x[0-9a-f]+, [^)]+/)
      name = substr($0, RSTART, RLENGTH); sub(/.*, /, "", name)
      if (name !~ /^(Super|Shift|Control|Alt|Caps|Num)_/) printf "%s%s:%s", separator, state, name
      if (name !~ /^(Super|Shift|Control|Alt|Caps|Num)_/) separator = " "
    }' "$work/xev.log"
}

declare -A KEYCODES=([super]=133 [shift]=50 [alt]=64 [ctrl]=37 [right_ctrl]=105 [caps]=66 [num]=77
  [a]=38 [f7]=73 [f9]=75 [f10]=76 [f11]=95 [f12]=96 [mouse_1]=87 [mouse_3]=89 [mouse_4]=83)
keyboard=$(xinput list --short | grep 'slave  keyboard' | grep -v XTEST | sed 's/.*id=\([0-9]*\).*/\1/' | head -1)

# press STEP... — +key, -key or milliseconds
press() {
  local step
  local -a steps=()
  for step in "$@"; do
    case $step in
      [+-]*) steps+=("${step:0:1}${KEYCODES[${step:1}]}") ;;
      *) steps+=("$step") ;;
    esac
  done
  "$work/press-keys" "$keyboard" "${steps[@]}"
}

# sends NAME WANT STEP... — then lets go of everything and checks that no modifier is stuck
sends() {
  local name=$1 want=$2 got after _
  shift 2
  : >"$work/xev.log"
  press "$@"
  for _ in {1..20}; do
    got=$(received_keys)
    [[ $got == "$want" ]] && break
    sleep 0.1
  done
  sleep 0.2
  got=$(received_keys)
  press -super -shift -alt -ctrl -right_ctrl
  : >"$work/xev.log"
  press +a -a
  for _ in {1..20}; do
    after=$(received_keys)
    [[ -n $after ]] && break
    sleep 0.1
  done
  if [[ $got == "$want" && $after == "$LOCKS:"[aA] ]]; then (( ++passed )); return 0; fi
  (( ++failed ))
  printf '  FAIL  %s\n        want: %s\n        got:  %s\n        then a: %s\n' "$name" "$want" "$got" "$after"
}

LOCKS=0x0
echo "keys through i3"
sends "no modifier held"           '0x4:c'                  +f9 -f9
sends "super and shift held"       '0x4:c'                  +super +shift +f9 -f9 300
sends "pressed again while held"   '0x4:c 0x4:c'            +super +shift +f9 -f9 300 +f9 -f9 300
sends "modifiers are held again"   '0x4:c 0x41:A'           +super +shift +f9 -f9 400 +a -a
sends "ctrl held for a ctrl chord" '0x4:c'                  +ctrl +f9 -f9 300
sends "right ctrl held"            '0x4:c'                  +right_ctrl +f9 -f9 300
sends "text with super held"       '0x0:h 0x0:i 0x0:Return' +super +f10 -f10 300
sends "--keep-modifiers"           '0x40:c'                 +super +f11 -f11 300
sends "window class is seen"       '0x0:x'                  +f12 -f12

echo "mouse buttons that send alt+shift+keypad"
sends "modifiers let go first"     '0x4:Tab'                +alt +shift +mouse_1 5 -shift -alt -mouse_1
sends "key let go first"           '0x4:Tab'                +alt +shift +mouse_1 5 -mouse_1 -shift -alt
sends "twice"                      '0x4:Tab 0x4:Tab'        +alt +shift +mouse_1 -shift -alt -mouse_1 150 +alt +shift +mouse_1 -shift -alt -mouse_1
sends "several keys"               '0x4:b 0x0:n'            +alt +shift +mouse_3 5 -mouse_3 40 -shift -alt
sends "modifiers never let go"     '0x4:Tab 0x0:a'          +alt +shift +mouse_4 5 -mouse_4 400 +a -a

echo "locks"
press +num -num
LOCKS=0x10
sends "NumLock stays on"           '0x14:Tab'               +alt +shift +mouse_1 5 -mouse_1 -shift -alt
press +num -num +caps -caps
LOCKS=0x2
sends "CapsLock doesn't change the text" '0x1:H 0x0:i 0x0:Return' +f7 -f7
press +caps -caps
LOCKS=0x0

echo "modifiers let go while keys are sent"
for delay in {0..120..8}; do
  sends "$delay ms after the key"  '0x4:c'                  +super +shift +f9 -f9 "$delay" -shift -super
done

echo
printf '%d passed, %d failed\n' "$passed" "$failed"
(( failed == 0 ))
