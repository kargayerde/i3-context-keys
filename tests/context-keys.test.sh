#!/usr/bin/env bash
# context-keys.test.sh — tests for i3-context-keys.sh: rule parsing (--check), rule errors, matching
# against made-up windows (CONTEXT_KEYS_FAKE_*, never sends keys), and a real tmux client (skipped
# without tmux / script).
#
# Usage:  bash tests/context-keys.test.sh [-v]

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
context_keys="$here/../i3-context-keys.sh"
verbose=0; [[ ${1:-} == -v ]] && verbose=1
pass=0 fail=0

ok()  { (( ++pass )); (( verbose )) && printf '  ok    %s\n' "$1"; return 0; }
bad() { (( ++fail )); printf '  FAIL  %s\n%s\n' "$1" "$2" | sed '2,$s/^/        /'; }

# check NAME EXPECTED_OUTPUT RULES... — --check prints EXPECTED and exits 0
check() {
  local name=$1 want=$2 got; shift 2
  got=$(bash "$context_keys" --no-notify --check "$@" 2>&1); local rc=$?
  if (( rc == 0 )) && [[ $got == "$want" ]]; then ok "$name"; else bad "$name" "exit $rc"$'\n'"want: $want"$'\n'"got:  $got"; fi
}
# reject NAME SUBSTRING RULES... — a rule error: exit 2, stderr contains SUBSTRING
reject() {
  local name=$1 want=$2 got; shift 2
  got=$(bash "$context_keys" --no-notify --check "$@" 2>&1); local rc=$?
  if (( rc == 2 )) && [[ $got == *"$want"* ]]; then ok "$name"; else bad "$name" "exit $rc, want 2 with: $want"$'\n'"got: $got"; fi
}
# match NAME WANT RULES... — WANT is a rule number or 'none'; window from FAKE_* variables
match() {
  local name=$1 want=$2 got rc; shift 2
  got=$(CONTEXT_KEYS_FAKE=1 CONTEXT_KEYS_FAKE_CLASS=${CLASS-} CONTEXT_KEYS_FAKE_INSTANCE=${INSTANCE-} CONTEXT_KEYS_FAKE_TITLE=${TITLE-} \
        CONTEXT_KEYS_FAKE_CHAIN=${CHAIN-} bash "$context_keys" --no-notify "$@" 2>&1); rc=$?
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
check "context fields" 'rule 1: args~prod & cwd=/tmp/* & mode=insert | url~a & workspace=2* & floating=yes => key:a' 'args~prod&cwd=/tmp/*&mode=insert|url~a&workspace=2*&floating=yes:a'
check "cwd in home"   "rule 1: cwd=$HOME/a* => key:a"                          'cwd=~/a*:a'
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
check "catch-all warning" $'rule 1: * => key:a\nrule 2: b => key:c\ni3-context-keys.sh: warning: rule 1 matches every window: the rules after it never run' '*:a b:c'

echo "rule errors"
reject "group without config" "unknown group '@a'"   '@a:b'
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
  bash "$context_keys" --no-notify "$@" >/dev/null 2>&1; local rc=$?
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
TITLE='Issues - https://github.com/i3/i3/issues'
match "url"                   1    'url~github\.com:a *:b'
match "other url"             2    'url~gitlab\.com:a *:b'
CONTEXT_KEYS_FAKE_WORKSPACE='2: web' match "workspace" 1 'workspace=2*:a *:b'
CONTEXT_KEYS_FAKE_FLOATING=yes match "floating" 1 'floating=yes:a *:b'
CLASS=Vivaldi-stable INSTANCE=web.whatsapp.com TITLE='WhatsApp' CHAIN=''
match "PWA instance"          1    'web.whatsapp.com:a vivaldi-stable:b'
match "no domain short name"  2    'whatsapp:a vivaldi-stable:b'
CLASS='' INSTANCE='' TITLE='' CHAIN=''
match "no window: catch-all"  1    '*:a'
match "no window: name"       none 'ghostty:a'

echo "config file"
config=$(mktemp)
# config_gives NAME EXIT_CODE SUBSTRING CONFIG OPTIONS...
config_gives() {
  local name=$1 want_rc=$2 want=$3 got rc
  printf '%s\n' "$4" >"$config"; shift 4
  got=$(bash "$context_keys" --no-notify --config "$config" "$@" 2>&1); rc=$?
  if (( rc == want_rc )) && [[ $got == *"$want"* ]]; then ok "$name"
  else bad "$name" "exit $rc, want $want_rc with: $want"$'\n'"got: $got"; fi
}
BINDINGS=$'# keys\ncopy = nvim:y *:ctrl-c\n\npaste =\n  nvim:p\n  # comment\n  *:ctrl-v'
config_gives "one line"          0 $'rule 1: nvim => key:y\nrule 2: * => key:ctrl+c' "$BINDINGS" -c -b copy
config_gives "indented lines"    0 $'rule 1: nvim => key:p\nrule 2: * => key:ctrl+v' "$BINDINGS" -c --bind=paste
config_gives "check everything"  0 $'copy\n  rule 1: nvim => key:y\n  rule 2: * => key:ctrl+c\npaste\n' "$BINDINGS" --check
config_gives "quotes need no escaping" 0 "type:':w'" 'save = nvim:Escape,type:":w",Return' -c -b save
config_gives "unknown binding"   2 'it has: copy paste'          "$BINDINGS" -c -b cut
config_gives "rule error column" 2 "$config:2, column 12: unknown field 'foo'" $'#\na =  x:b   foo=x:y' -c
config_gives "defined twice"     2 ":2: 'a' is already defined on line 1" $'a = x:y\na = x:z' -c
config_gives "no rules"          2 ":1: 'a' has no rules"        'a =' -c
GROUPS_CONFIG=$'@browser = firefox | chromium\n@app =\n  @browser\n  title~mail&!mpv\nback = @browser:alt-Left  !@app:x  *:y'
config_gives "groups"            0 $'@browser = firefox | chromium\n@app = @browser | title~mail & !mpv\nback\n  rule 1: @browser => key:alt+Left\n  rule 2: !@app => key:x' "$GROUPS_CONFIG" -c
config_gives "group defined below its use" 0 'rule 1: @a => key:x' $'b = @a:x\n@a = foo' -c -b b
config_gives "quoted @ is no group" 0 "rule 1: '@a' => key:x"    'b = "@a":x' -c -b b
config_gives "unknown group"     2 ":1, column 5: unknown group '@a'" 'b = @a:x' -c
config_gives "group in itself"   2 ":2, column 3: unknown group '@a'" $'@a = foo\n  @a\nb = @a:x' -c
config_gives "group with an action" 2 "expected '&' or '|' between" $'@a = foo:x\nb = @a:x' -c
config_gives "group without |"   2 "expected '&' or '|' between" $'@a = foo bar\nb = @a:x' -c
config_gives "empty group"       2 ":1: '@a' has no patterns"    $'@a =\nb = x:y' -c
config_gives "group is no binding" 2 "no binding '@a'"           $'@a = foo\nb = @a:x' -b @a
config_gives "stray line"        2 ':1: expected NAME = RULES'   'nvim:y' -c
config_gives "rules before a name" 2 ':1: expected NAME = RULES' '  nvim:y' -c
config_gives "empty config"      2 'no bindings in'              '# nothing' -c
config_gives "bind and rules"    2 "can't be combined"           "$BINDINGS" -b copy a:b
config_gives "unreachable rule"  0 'warning: a: rule 1 matches every window' 'a = *:x b:y' -c
# picks NAME RULE CLASS CHAIN TITLE — which rule of the binding "back" wins
picks() {
  local got
  got=$(CONTEXT_KEYS_FAKE=1 CONTEXT_KEYS_FAKE_CLASS=$3 CONTEXT_KEYS_FAKE_CHAIN=$4 CONTEXT_KEYS_FAKE_TITLE=${5-} \
        bash "$context_keys" --no-notify --config "$config" -b back 2>&1)
  if [[ $got == "match: rule $2 "* ]]; then ok "$1"; else bad "$1" "want rule $2"$'\n'"got: $got"; fi
}
printf '%s\n' "$GROUPS_CONFIG" >"$config"
picks "group matches"            1 chromium ''
picks "negated group"            2 gimp ''
picks "nested group, and"        3 gimp '' 'Mail'
picks "not inside a group"       2 gimp mpv 'Mail'
printf '%s\n' '@editor = cmd=vim|nano' 'back = @editor&xterm:a *:b' >"$config"
picks "group sees programs"      1 xterm 'tmux nano'
picks "group and window"         2 urxvt 'tmux nano'
rm "$config"
opt "missing config" 2 --config "$config" --bind copy
opt "bad wait"       2 --wait soon a:b

got=$(bash "$context_keys" --config "$here/../example.conf" --check 2>&1); rc=$?
if (( rc == 0 )) && [[ $got != *warning* ]]; then ok "example.conf"; else bad "example.conf" "exit $rc"$'\n'"$got"; fi

echo "config next to the script"
standalone=$(mktemp -d)
mkdir -p "$standalone/bin" "$standalone/links" "$standalone/xdg/i3-context-keys"
cp "$context_keys" "$standalone/bin/keys.sh"
ln -s ../bin/keys.sh "$standalone/links/keys"
# finds NAME EXIT_CODE SUBSTRING SCRIPT OPTIONS...
finds() {
  local name=$1 want_rc=$2 want=$3 script=$4 got rc; shift 4
  got=$(XDG_CONFIG_HOME=$standalone/xdg bash "$standalone/$script" --no-notify "$@" 2>&1); rc=$?
  if (( rc == want_rc )) && [[ $got == *"$want"* ]]; then ok "$name"
  else bad "$name" "exit $rc, want $want_rc with: $want"$'\n'"got: $got"; fi
}
finds "no config: both places named" 2 "create $standalone/bin/i3-context-keys.conf or $standalone/xdg/i3-context-keys/config" bin/keys.sh -c -b a
echo 'a = user:x' >"$standalone/xdg/i3-context-keys/config"
finds "user config"               0 'rule 1: user => key:x'   bin/keys.sh -c -b a
echo 'a = beside:x' >"$standalone/bin/i3-context-keys.conf"
finds "next to the script first"  0 'rule 1: beside => key:x' bin/keys.sh -c -b a
finds "script run by a symlink"   0 'rule 1: beside => key:x' links/keys -c -b a
finds "--config wins"             0 'rule 1: user => key:x'   bin/keys.sh --config "$standalone/xdg/i3-context-keys/config" -c -b a
rm -rf "$standalone"

echo "dependencies"
bash_path=$(command -v bash)
tools=$(mktemp -d)
check_deps() { got=$(PATH=$tools "$bash_path" "$context_keys" --check-deps 2>&1); rc=$?; }
check_deps
if (( rc == 3 )) && [[ $got == *'missing  xprop '*'missing  flock '* ]]; then ok "--check-deps, nothing installed"
else bad "--check-deps, nothing installed" "exit $rc, want 3"$'\n'"got: $got"; fi
# needs NAME SUBSTRING OPTIONS... — exit 3 with only the tools in $tools installed
needs() {
  local name=$1 want=$2 got rc; shift 2
  got=$(DISPLAY=:stub PATH=$tools "$bash_path" "$context_keys" --no-notify "$@" 2>&1); rc=$?
  if (( rc == 3 )) && [[ $got == *"$want" ]]; then ok "$name"; else bad "$name" "exit $rc, want 3 with: $want"$'\n'"got: $got"; fi
}
needs "lists everything missing" 'not installed: xdotool xprop ps' '*:a'
needs "i3-msg for i3 actions"    'not installed: xdotool xprop ps i3-msg' 'x:a' '*:b,i3:"workspace next"'
printf '#!%s\nexit 1\n' "$bash_path" >"$tools/xdotool"
chmod +x "$tools/xdotool"
cp "$tools/xdotool" "$tools/ps"
needs "lists only what is missing" 'not installed: xprop' '*:a'
cp "$tools/xdotool" "$tools/xprop"
check_deps
if (( rc == 0 )) && [[ $got == *'ok       xprop '*'missing  flock '* ]]; then ok "--check-deps, only optional ones missing"
else bad "--check-deps, only optional ones missing" "exit $rc, want 0"$'\n'"got: $got"; fi
rm -rf "$tools"

echo "suggested rules"
# suggests NAME WANT — the "try:" line for the window from the FAKE_* variables
suggests() {
  local got
  got=$(CONTEXT_KEYS_FAKE=1 CONTEXT_KEYS_FAKE_CLASS=$CLASS CONTEXT_KEYS_FAKE_INSTANCE=$INSTANCE CONTEXT_KEYS_FAKE_CHAIN=$CHAIN \
        bash "$context_keys" --context 2>&1)
  if [[ $got == *$'\ntry:       '"$2" ]]; then ok "$1"; else bad "$1" "want: $2"$'\n'"got: $got"; fi
}
CLASS=com.mitchellh.ghostty INSTANCE=ghostty CHAIN='tmux nvim'
suggests "program, then window" 'nvim:KEY  ghostty:KEY'
CHAIN=zsh
suggests "no rule for a shell"  'ghostty:KEY'
CLASS=Foo INSTANCE='my app' CHAIN=''
suggests "quoted name"          "'my app':KEY"

echo "actions (stand-in X tools)"
stub=$(mktemp -d)
printf '#!/bin/sh\ncase $1 in key|type) echo "$*" >>"%s/calls" ;; *) exit 1 ;; esac\n' "$stub" >"$stub/xdotool"
printf '#!/bin/sh\nexit 1\n' >"$stub/xprop"
chmod +x "$stub/xdotool" "$stub/xprop"
# sends NAME WANT OPTIONS... — the xdotool calls that were made
sends() {
  local name=$1 want=$2 got; shift 2
  : >"$stub/calls"
  DISPLAY=:stub XDG_RUNTIME_DIR=$stub PATH=$stub:$PATH bash "$context_keys" --no-notify "$@"
  got=$(<"$stub/calls")
  if [[ $got == "$want" ]]; then ok "$name"; else bad "$name" "want: $want"$'\n'"got: $got"; fi
}
sends "keys in one call"  'key --delay 12 -- ctrl+b n'  '*:ctrl-b,n'
sends "keep modifiers"    'key --delay 12 -- ctrl+b'    --keep-modifiers '*:ctrl-b'
sends "keys around text"  $'key --delay 5 -- Escape\ntype --delay 5 -- :w\nkey --delay 5 -- Return' --key-delay 5 '*:Escape,type:":w",Return'
sends "none sends nothing" ''                           '*:none'
sends "delay and wait"    'key --delay 12 -- a' --delay 10 --wait 0.01 '*:a'
rm -rf "$stub"

echo "lock (stand-in X tools)"
if command -v flock >/dev/null; then
  stub=$(mktemp -d)
  printf '#!/bin/sh\nexit 1\n' >"$stub/xdotool"
  cp "$stub/xdotool" "$stub/xprop"
  chmod +x "$stub/xdotool" "$stub/xprop"
  act() { DISPLAY=:stub XDG_RUNTIME_DIR=$stub PATH=$stub:$PATH bash "$context_keys" --no-notify "$@" 2>&1; }
  # free NAME — the next press gets the lock without a warning
  free() {
    local got rc
    got=$(act '*:none'); rc=$?
    if (( rc == 0 )) && [[ -z $got ]]; then ok "$1"; else bad "$1" "exit $rc"$'\n'"got: $got"; fi
  }
  act '*:exec:"sleep 4 >/dev/null 2>&1 &"' >/dev/null
  free "background exec doesn't hold the lock"
  act '*:exec:"sleep 4 >/dev/null 2>&1 &",none' >/dev/null
  free "nor when actions follow it"
  act "*:exec:'touch \"$stub/started\"; sleep 4'" >/dev/null &
  lpid=$!
  for _ in {1..30}; do [[ -e $stub/started ]] && break; sleep 0.1; done
  free "last exec in the foreground doesn't hold the lock"
  wait "$lpid"
  act "*:exec:'touch \"$stub/chain\"; sleep 1',exec:'touch \"$stub/done\"',none" >/dev/null &
  lpid=$!
  for _ in {1..30}; do [[ -e $stub/chain ]] && break; sleep 0.1; done
  got=$(act "*:exec:'test -e \"$stub/done\"'"); rc=$?
  if (( rc == 0 )); then ok "a second press waits for a chain"; else bad "a second press waits for a chain" "exit $rc: $got"; fi
  wait "$lpid"
  act '*:exec:"exit 3"' >/dev/null; rc=$?
  if (( rc == 4 )); then ok "failed exec exits 4"; else bad "failed exec exits 4" "exit $rc"; fi
  rm -rf "$stub"
else
  echo "  skip  (needs flock)"
fi

echo "matching (real tmux client)"
if command -v tmux >/dev/null && command -v script >/dev/null; then
  sock="context-keys-test-$$"
  tmux -L "$sock" -f /dev/null new-session -d -s t -x 80 -y 24 'sleep 30' 2>/dev/null
  TERM=xterm-256color script -qfc "tmux -L $sock attach -t t" /dev/null < <(sleep 30) >/dev/null 2>&1 &
  spid=$!
  got=''
  for _ in {1..30}; do
    sleep 0.1
    got=$(CONTEXT_KEYS_FAKE=1 CONTEXT_KEYS_FAKE_CLASS=xterm CONTEXT_KEYS_FAKE_PID=$spid bash "$context_keys" --no-notify -x 'cmd=sleep:a' 2>&1)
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
