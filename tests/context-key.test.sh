#!/usr/bin/env bash
# context-key.test.sh — tests for context-key.sh: rule parsing (--check), rule errors, matching
# against made-up windows (CTXKEY_FAKE_*, never sends keys), and a real tmux client (skipped
# without tmux / script).
#
# Usage:  bash tests/context-key.test.sh [-v]

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
ck="$here/../context-key.sh"
verbose=0; [[ ${1:-} == -v ]] && verbose=1
pass=0 fail=0

ok()  { (( ++pass )); (( verbose )) && printf '  ok    %s\n' "$1"; return 0; }
bad() { (( ++fail )); printf '  FAIL  %s\n%s\n' "$1" "$2" | sed '2,$s/^/        /'; }

# check NAME EXPECTED_OUTPUT RULES... — --check prints EXPECTED and exits 0
check() {
  local name=$1 want=$2 got; shift 2
  got=$(bash "$ck" --no-notify --check "$@" 2>&1); local rc=$?
  if (( rc == 0 )) && [[ $got == "$want" ]]; then ok "$name"; else bad "$name" "exit $rc"$'\n'"want: $want"$'\n'"got:  $got"; fi
}
# reject NAME SUBSTRING RULES... — a rule error: exit 2, stderr contains SUBSTRING
reject() {
  local name=$1 want=$2 got; shift 2
  got=$(bash "$ck" --no-notify --check "$@" 2>&1); local rc=$?
  if (( rc == 2 )) && [[ $got == *"$want"* ]]; then ok "$name"; else bad "$name" "exit $rc, want 2 with: $want"$'\n'"got: $got"; fi
}
# match NAME WANT RULES... — WANT is a rule number or 'none'; window from FAKE_* variables
match() {
  local name=$1 want=$2 got rc; shift 2
  got=$(CTXKEY_FAKE=1 CTXKEY_FAKE_CLASS=${CLASS-} CTXKEY_FAKE_INSTANCE=${INSTANCE-} CTXKEY_FAKE_TITLE=${TITLE-} \
        CTXKEY_FAKE_CHAIN=${CHAIN-} bash "$ck" --no-notify "$@" 2>&1); rc=$?
  if [[ $want == none ]]; then
    if (( rc == 1 )) && [[ $got == 'match: none' ]]; then ok "$name"; else bad "$name" "exit $rc, want 1 / match: none"$'\n'"got: $got"; fi
  elif (( rc == 0 )) && [[ $got == "match: rule $want "* ]]; then ok "$name"
  else bad "$name" "exit $rc, want rule $want"$'\n'"got: $got"; fi
}

echo "parsing"
check basic $'rule 1: nvim => key:p\nrule 2: ghostty => key:ctrl+shift+v\nrule 3: * => key:ctrl+v' \
  'nvim:p  ghostty:ctrl-shift-v  *:ctrl-v'
check "or"            'rule 1: vivaldi-stable | discord => key:ctrl+Tab'       'vivaldi-stable|discord:ctrl-Tab'
check "and, not"      'rule 1: ghostty & !nvim => key:ctrl+shift+Right'        'ghostty&!nvim:ctrl-shift-Right'
check "double not"    'rule 1: nvim => key:a'                                  '!!nvim:a'
check "and over or"   'rule 1: a & b | c & !d => key:x'                        'a&b|c&!d:x'
check "regex field"   "rule 1: title~'pull request' => key:ctrl+Return"       'title~"pull request":ctrl-Return'
check "regex anchors" "rule 1: title~'^foo\$' => key:a"                        'title~^foo$:a'
check "glob in quotes" "rule 1: cmd='@(vim|nvim)' => key:p"                    'cmd="@(vim|nvim)":p'
check "sequence"      "rule 1: nvim => key:Escape, type:':w', key:Return"     'nvim:Escape,type:":w",Return'
check "minus key"     'rule 1: x => key:ctrl+minus'                            'x:ctrl--'
check "plus key"      'rule 1: x => key:shift+plus'                            'x:shift-+'
check "bare minus"    'rule 1: x => key:minus'                                 'x:-'
check "+ separator"   'rule 1: x => key:ctrl+alt+Delete'                       'x:ctrl+alt+del'
check "case"          'rule 1: x => key:ctrl+shift+Escape'                     'x:CTRL+Shift+esc'
check "mod names"     'rule 1: x => key:super+ctrl+meta+ISO_Level3_Shift+k'    'x:win-control-meta-altgr-k'
check "f keys"        'rule 1: x => key:F5, key:shift+F12'                     'x:f5,shift-F12'
check "key names"     'rule 1: x => key:Prior, key:Next, key:BackSpace, key:Insert, key:space' 'x:pgup,pgdn,bs,ins,spc'
check "lone modifier" 'rule 1: x => key:Shift_L, key:ctrl+Alt_L'              'x:shift,ctrl-alt'
check "keysym"        'rule 1: x => key:XF86Back'                              'x:XF86Back'
check "keysym case fix" 'rule 1: x => key:XF86Back'                            'x:xf86back'
check "punctuation"   'rule 1: x => key:ctrl+semicolon, key:shift+slash'       "x:'ctrl-;',shift-/"
check "unicode key"   'rule 1: x => key:U011F'                                 'x:ğ'
check "hex keysym"    'rule 1: x => key:0xff0d'                                'x:0xff0d'
check "sleep"         'rule 1: x => sleep:0.150, sleep:0.5, sleep:2, sleep:10'  'x:sleep:150ms,sleep:0.5,sleep:2s,sleep:10'
check "none / pass"   $'rule 1: x => none\nrule 2: y => none'                  'x:none y:PASS'
check "quoted pattern" "rule 1: 'x;y' => key:a"                                '"x;y":a'
check "escaped space" "rule 1: 'a b' => key:c"                                 'a\ b:c'
check "type escapes"  "rule 1: x => type:'he said \"hi\" \\o/'"                'x:type:"he said \"hi\" \\o/"'
check "type keeps :"  "rule 1: x => type:'a:b'"                                'x:type:a:b'
check "kind case"     "rule 1: x => type:hi"                                   'x:TYPE:hi'
check "exec"          "rule 1: x => exec:'notify-send hi'"                     'x:exec:"notify-send hi"'
check "i3"            "rule 1: x => i3:'workspace next'"                       "x:i3:'workspace next'"
check "empty quoted pattern" "rule 1: title='' => key:a"                       'title="":a'
check "separators"    $'rule 1: a => key:b\nrule 2: c => key:d\nrule 3: e => key:f' $' a:b;c:d\n\te:f ;'
check "several args"  $'rule 1: a => key:b\nrule 2: c => key:d\nrule 3: e => key:f' 'a:b' 'c:d;e:f'
check "fields"        "rule 1: class=Foo & instance=bar & title=baz & cmd=htop & proc=tmux => key:q" \
  'class=Foo&instance=bar&title=baz&cmd=htop&proc=tmux:q'
check "field case"    'rule 1: title=x => key:a'                               'TITLE=x:a'
check "pattern keeps = and ~" "rule 1: title='a=b~c' => key:a"                 'title=a=b~c:a'
check "catch-all warning" $'rule 1: * => key:a\nrule 2: b => key:c\ncontext-key.sh: warning: rule 1 matches every window: the rules after it never run' '*:a b:c'

echo "rule errors"
reject "no action"          "expected '&', '|' or ':'"   'nvim'
reject "no pattern"         'expected a pattern'          ':p'
reject "empty alternative"  'expected a pattern'          'a|:b'
reject "nothing after :"    'expected an action'          'nvim:'
reject "trailing comma"     'expected an action'          'nvim:p,'
reject "unknown field"      "unknown field 'foo'"         'foo=bar:a'
reject "no app field"       "unknown field 'app'"         'app=x:a'
reject "quoted field"       "field name can't be quoted"  '"class"=x:a'
reject "missing field"      'missing field name'          '=x:a'
reject "empty pattern"      'empty pattern'               'title=:a'
reject "bad regex"          'invalid regular expression'  'title~"(":a'
reject "unknown kind"       "unknown action kind 'bogus'" 'nvim:bogus:x'
reject "quoted kind"        "action kind can't be quoted" 'nvim:"type":x'
reject "empty value"        'empty value'                 'nvim:type:'
reject "missing key"        'missing key after'           'nvim:ctrl-'
reject "missing modifier"   'missing modifier before'     'nvim:-c'
reject "empty modifier"     'empty modifier'              'nvim:ctrl--shift-c'
reject "unknown modifier"   "unknown modifier 'foo'"      'nvim:foo-c'
reject "twice"              'given twice'                 'nvim:ctrl-control-c'
reject "unknown key"        "unknown key 'NoSuchKey'"     'nvim:ctrl-NoSuchKey'
reject "bad key chars"      "unknown key 'a.b'"           'nvim:a.b'
reject "single quote"       'unterminated single quote'   "nvim:'abc"
reject "double quote"       'unterminated double quote'   'nvim:"abc'
reject "lone backslash"     'backslash at the end'        'nvim:a\'
reject "sleep too long"     'limited to 10 s'             'x:sleep:20'
reject "sleep ms too long"  'limited to 10 s'             'x:sleep:10001ms'
reject "sleep 10.5"         'limited to 10 s'             'x:sleep:10.5'
reject "sleep ms fraction"  'whole number'                'x:sleep:1.5ms'
reject "sleep junk"         'sleep takes a number'        'x:sleep:abc'
reject "no rules"           'no rules'                    ' ;; '
reject "control char"       'control character'           $'a:\x01b'
reject "column"             'argument 1, column 9'        'nvim:p  foo=bar:a'
reject "argument number"    'argument 2, column 1'        'a:b' ':c'
reject "type then colon"    "unknown action kind 'x'"     'type:x:y'

echo "options"
opt() {
  local name=$1 want_rc=$2; shift 2
  bash "$ck" --no-notify "$@" >/dev/null 2>&1; local rc=$?
  if (( rc == want_rc )); then ok "$name"; else bad "$name" "exit $rc, want $want_rc"; fi
}
opt "no arguments"     2
opt "unknown option"   2 --bogus a:b
opt "bad delay"        2 --delay abc a:b
opt "bad window"       2 --window xyz a:b
opt "missing value"    2 --delay
opt "help"             0 --help
opt "version"          0 -V
opt "clustered flags"  0 -cv a:b
opt "-- ends options"  0 --check -- '-x:a'

echo "matching (made-up windows)"
VIM='cmd="@(vi|vim|nvim)"' TERMS='"@(ghostty|urxvt)"'
CLASS=com.mitchellh.ghostty INSTANCE=ghostty TITLE='tmux a' CHAIN='tmux nvim'
match "nvim in tmux"          1    "$VIM:p $TERMS:ctrl-shift-v *:ctrl-v"
match "bare word = cmd"       1    'nvim:p *:x'
match "matching ignores case" 1    'NVIM:p *:x'
match "no built-in aliases"   none 'vim:p terminal:x'
match "not nvim"              2    "ghostty&!$VIM:a *:b"
match "proc sees tmux"        1    'proc=tmux:a'
match "cmd is the inner one"  none 'cmd=tmux:a'
match "cmd glob"              1    'cmd="?vim":a'
match "bare word = instance"  1    'ghostty:a'
match "bare word = class"     1    'com.mitchellh.ghostty:a'
match "no short names"        none 'mitchellh:a'
match "class glob"            1    'class=com.*:a'
match "title regex"           1    'title~^TMUX:a'
CHAIN='tmux zsh'
match "shell prompt"          2    "$VIM:p ghostty&cmd=zsh:x *:y"
match "plain terminal"        2    "$VIM:p $TERMS:ctrl-shift-v *:ctrl-v"
CLASS=URxvt INSTANCE=urxvt TITLE=htop CHAIN='htop'
match "htop by cmd"           1    'htop:q *:x'
match "urxvt by instance"     1    "$TERMS:a"
CLASS=Vivaldi-stable INSTANCE=vivaldi-stable TITLE='Fix login: Pull Request #3 - Vivaldi' CHAIN=''
match "falls through"         3    "$VIM:p $TERMS:ctrl-shift-v *:ctrl-v"
match "exact instance"        1    'vivaldi-stable:a'
match "no vivaldi short name" none 'vivaldi:a'
match "glob for a family"     1    'vivaldi*:a'
match "title regex"           1    'title~"pull request":a *:b'
match "title glob whole"      2    'title=pull*:a *:b'
match "or"                    1    'discord|vivaldi-stable:a'
match "no rule"               none "$VIM:p ghostty:x"
match "none wins"             1    'vivaldi-stable:none *:x'
match "negated catch-all"     none '!*:a'
CLASS=Vivaldi-stable INSTANCE=web.whatsapp.com TITLE='WhatsApp' CHAIN=''
match "PWA instance"          1    'web.whatsapp.com:a vivaldi-stable:b'
match "no domain short name"  2    'whatsapp:a vivaldi-stable:b'
CLASS='' INSTANCE='' TITLE='' CHAIN=''
match "no window: catch-all"  1    '*:a'
match "no window: name"       none 'ghostty:a'

echo "matching (real tmux client)"
if command -v tmux >/dev/null && command -v script >/dev/null; then
  sock="ctxkey-test-$$"
  tmux -L "$sock" -f /dev/null new-session -d -s t -x 80 -y 24 'sleep 30' 2>/dev/null
  script -qfc "tmux -L $sock attach -t t" /dev/null < <(sleep 30) >/dev/null 2>&1 &
  spid=$!
  got=''
  for _ in {1..30}; do
    sleep 0.1
    got=$(CTXKEY_FAKE=1 CTXKEY_FAKE_CLASS=xterm CTXKEY_FAKE_PID=$spid bash "$ck" --no-notify -x 'cmd=sleep:a' 2>&1)
    [[ $got == *'match:     rule 1'* ]] && break
  done
  if [[ $got == *'proc:      tmux > sleep'* && $got == *'match:     rule 1'* ]]; then ok "tmux pane command"
  else bad "tmux pane command" "$got"; fi
  tmux -L "$sock" kill-server 2>/dev/null
  kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
else
  echo "  skip  (needs tmux and script)"
fi

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
