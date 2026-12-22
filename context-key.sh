#!/usr/bin/env bash
# context-key.sh — one key binding, a different action per focused program (context-aware keybinds).
#
# Version: 1.3.0
# Last updated: 2026-12-22
#
# Usage:  context-key.sh [OPTIONS] RULES...          (context-key.sh --help: grammar, options, examples)
#         context-key.sh 'nvim:p  ghostty:ctrl-shift-v  *:ctrl-v'
# i3:     bind it with --release, so the keys it sends don't mix with the binding's own modifiers.
# Needs:  xdotool, xprop, ps; optional: tmux (programs inside tmux), notify-send (errors), i3-msg (i3: actions)
# Tests:  bash tests/context-key.test.sh; bash tests/tmux.test.sh

set -uo pipefail
shopt -s extglob

readonly PROG=${0##*/} VERSION=1.3.0
readonly US=$'\x1f' RS=$'\x1e' GS=$'\x1d'

declare -A PUNCT=(
  [' ']=space ['!']=exclam ['"']=quotedbl ['#']=numbersign ['$']=dollar ['%']=percent ['&']=ampersand
  ["'"]=apostrophe ['(']=parenleft [')']=parenright ['*']=asterisk ['+']=plus [',']=comma ['-']=minus
  ['.']=period ['/']=slash [':']=colon [';']=semicolon ['<']=less ['=']=equal ['>']=greater ['?']=question
  ['@']=at ['[']=bracketleft ['\']=backslash [']']=bracketright ['^']=asciicircum ['_']=underscore
  ['`']=grave ['{']=braceleft ['|']=bar ['}']=braceright ['~']=asciitilde
)

usage() {
  cat <<'EOF'
Usage: context-key.sh [OPTIONS] RULES...

Looks at the focused window and runs the actions of the first rule that matches it.
Each argument holds one or more rules, separated by whitespace or ';'. Rules are tried
left to right; the first match wins. Nothing matches: nothing happens (exit 1).

Grammar
  RULE      MATCH:ACTIONS
  MATCH     TERM ('&' TERM)* ('|' TERM ('&' TERM)*)*      '&' binds tighter than '|'
  TERM      ['!'] [FIELD OP] PATTERN                     '!' negates the term
  FIELD     class      WM_CLASS class                    Vivaldi-stable, com.mitchellh.ghostty
            instance   WM_CLASS instance                 vivaldi-stable, web.whatsapp.com
            title      window title
            cmd        program in the terminal's foreground, inside tmux too: nvim, htop, zsh
            proc       any program on that path: tmux, nvim
  OP        =  glob (* ? [...] @(a|b)), whole value, case-insensitive
            ~  extended regex, anywhere in the value, case-insensitive
  PATTERN   without FIELD (a bare word): matched against class, instance, cmd and proc, as they
            are (no short names: vivaldi-stable, not vivaldi). A bare * matches every window (also
            none focused). No names are built in: cmd="@(vi|vim|nvim)" (quoted: | separates alternatives)

  Several tabs in one window: when the focused one can't be identified, a rule wins only if
  it matches whichever tab is focused. The window title is never used to guess.

  ACTIONS   ACTION (',' ACTION)*                         run in order
  ACTION    CHORD            a key chord (the default kind)
            key:CHORD        the same, explicit
            type:TEXT        type text
            exec:COMMAND     run a shell command (bash -c), with CTXKEY_WINDOW CTXKEY_CLASS
                             CTXKEY_INSTANCE CTXKEY_TITLE CTXKEY_CMD set
            i3:COMMAND       run an i3 command (i3-msg)
            sleep:N[ms|s]    wait (at most 10 s)
            none             do nothing (the rule still wins: later rules are not tried)
  CHORD     [MOD(-|+)]...KEY                             ctrl-shift-v  ctrl+Tab  alt-Left  ctrl--
  MOD       ctrl  shift  alt  super (win)  hyper  meta  altgr
  KEY       one character (a A 1 - . /), a name (esc enter tab space bs del ins home end pgup
            pgdn up down left right f1-f35 menu print), or any X keysym (XF86Back, adiaeresis, U20AC)

  Quoting   '...' or "..." keep spaces and : | & , ; = ~ ! together; \ escapes one character.
            Quotes don't switch off glob characters: write [*] for a literal *.

Options
  -n, --dry-run        show the window, the matching rule and its actions; do nothing
  -c, --check          only parse the rules and print them normalized (no X needed)
  -x, --context        show how the focused window looks to the rules (+ which rule matches)
  -w, --window ID      use this window (decimal or 0x hex) instead of the focused one
  -d, --delay MS       wait MS milliseconds before acting
      --key-delay MS   delay between the keys of a sequence (default 12)
      --notify         also notify when no rule matches
      --no-notify      never notify (default: errors notify when stderr is not a terminal)
  -v, --verbose        log the decision to stderr
  -h, --help           this help
  -V, --version        print the version

Exit status
  0 acted (or would, with -n)   1 no rule matched   2 bad usage or rule   3 tool or X missing
  4 an action failed

Examples
  context-key.sh 'cmd="@(vim|nvim)":p  ghostty|urxvt:ctrl-shift-v  *:ctrl-v'        paste
  context-key.sh 'nvim:Escape,type:":w",Return  *:ctrl-s'                           save
  context-key.sh 'vivaldi-stable|discord:ctrl-Tab  ghostty&!nvim:ctrl-shift-Right'
  context-key.sh 'title~"pull request":ctrl-Return  *:none'
  context-key.sh 'htop:q  instance=web.whatsapp.com:ctrl-alt-shift-n'
  sleep 3; context-key.sh --context                                      inspect another window
EOF
}

# ---------------------------------------------------------------------------------------- output
opt_dry=0 opt_check=0 opt_context=0 opt_window='' opt_delay=0 opt_key_delay=12 opt_verbose=0 opt_notify=auto

notify() {
  command -v notify-send >/dev/null 2>&1 || return 0
  notify-send -a "$PROG" -h string:x-dunst-stack-tag:context-key "$@" >/dev/null 2>&1 || true
}
notify_errors() { [[ $opt_notify == on ]] || { [[ $opt_notify == auto ]] && [[ ! -t 2 ]]; }; }
die() {
  local code=$1; shift
  printf '%s: %s\n' "$PROG" "$*" >&2
  notify_errors && notify -u critical "$PROG" "$*"
  exit "$code"
}
log() { (( opt_verbose )) && printf '%s: %s\n' "$PROG" "$*" >&2; return 0; }
warn() { printf '%s: warning: %s\n' "$PROG" "$*" >&2; }

# ---------------------------------------------------------------------------------------- parser
# A rule is stored as three strings:
#   RULE_MATCH  alternatives joined by RS, each = terms joined by US, each term = neg GS field GS op GS pattern
#   RULE_ACT    actions joined by RS, each = kind GS value
#   RULE_SRC    the rule as written (messages)
RULE_MATCH=() RULE_ACT=() RULE_SRC=()
SRC='' LEN=0 POS=0 ARGN=0 WORD='' WQUOTED=0

perr() {   # perr MESSAGE COLUMN — report a rule error with a caret under the column, exit 2
  local msg=$1 col=$2 shown=${SRC//[$'\t\n\r']/ }
  printf '%s: argument %d, column %d: %s\n' "$PROG" "$ARGN" "$((col + 1))" "$msg" >&2
  printf '  %s\n  %*s^\n' "$shown" "$col" '' >&2
  notify_errors && notify -u critical "$PROG: rule error" "argument $ARGN, column $((col + 1)): $msg"
  exit 2
}

# read_word STOPCHARS — read one word from SRC at POS into WORD. Stops (without consuming) at
# unquoted whitespace, ';' or any STOPCHAR. '...' is literal, "..." takes \" and \\, \ escapes one
# character. WQUOTED=1 when any part was quoted or escaped.
read_word() {
  local stop=$1 c start
  WORD='' WQUOTED=0
  while (( POS < LEN )); do
    c=${SRC:POS:1}
    case $c in
      "'")
        WQUOTED=1 start=$POS; (( ++POS ))
        while (( POS < LEN )) && [[ ${SRC:POS:1} != "'" ]]; do WORD+=${SRC:POS:1}; (( ++POS )); done
        (( POS < LEN )) || perr "unterminated single quote" "$start"
        (( ++POS )) ;;
      '"')
        WQUOTED=1 start=$POS; (( ++POS ))
        while (( POS < LEN )); do
          c=${SRC:POS:1}
          [[ $c == '"' ]] && break
          if [[ $c == '\' ]]; then
            (( ++POS )); (( POS < LEN )) || break
            c=${SRC:POS:1}
            [[ $c == '"' || $c == '\' ]] || WORD+='\'
          fi
          WORD+=$c; (( ++POS ))
        done
        (( POS < LEN )) || perr "unterminated double quote" "$start"
        (( ++POS )) ;;
      '\')
        (( POS + 1 < LEN )) || perr "backslash at the end (nothing to escape)" "$POS"
        WQUOTED=1 WORD+=${SRC:POS+1:1}; POS=$(( POS + 2 )) ;;
      *)
        [[ $c == [[:space:]] || $c == ';' || $stop == *"$c"* ]] && return 0
        WORD+=$c; (( ++POS )) ;;
    esac
  done
}

parse_spec() {   # parse_spec TEXT ARGNUMBER — append the rules of one argument
  SRC=$1 LEN=${#1} POS=0 ARGN=$2
  local t=${SRC//[$'\t\n\r']/ } pre
  if [[ $t == *[[:cntrl:]]* ]]; then pre=${t%%[[:cntrl:]]*}; perr "control character in the rules" "${#pre}"; fi
  local before=${#RULE_SRC[@]}
  while :; do
    while (( POS < LEN )) && [[ ${SRC:POS:1} == [[:space:]] || ${SRC:POS:1} == ';' ]]; do (( ++POS )); done
    (( POS < LEN )) || break
    parse_rule
  done
  (( ${#RULE_SRC[@]} > before )) || { POS=0; perr "no rules in this argument (a rule is MATCH:ACTION)" 0; }
}

parse_rule() {
  local start=$POS neg field op pat tpos ppos c
  local -a alts=() terms=() acts=()
  # MATCH
  while :; do
    neg=0
    while [[ ${SRC:POS:1} == '!' ]]; do neg=$(( 1 - neg )); (( ++POS )); done
    tpos=$POS
    read_word '|&:=~'
    if [[ ${SRC:POS:1} == [=~] ]]; then
      (( WQUOTED )) && perr "a field name can't be quoted" "$tpos"
      [[ -n $WORD ]] || perr "missing field name before '${SRC:POS:1}'" "$POS"
      field=${WORD,,}
      case $field in
        class|instance|title|cmd|proc) ;;
        *) perr "unknown field '$WORD' (class, instance, title, cmd, proc)" "$tpos" ;;
      esac
      op=${SRC:POS:1}; (( ++POS )); ppos=$POS
      read_word '|&:'
      pat=$WORD
      [[ -n $pat || $WQUOTED == 1 ]] || perr "empty pattern after '$field$op' (\"\" matches an empty value)" "$ppos"
      if [[ $op == '~' ]]; then
        [[ '' =~ $pat ]]
        (( $? == 2 )) && perr "invalid regular expression '$pat'" "$ppos"
      fi
    else
      [[ -n $WORD || $WQUOTED == 1 ]] || perr "expected a pattern (a rule is MATCH:ACTION)" "$tpos"
      field=auto op='=' pat=$WORD
    fi
    terms+=("$neg$GS$field$GS$op$GS$pat")
    c=${SRC:POS:1}
    case $c in
      '&') (( ++POS )) ;;
      '|') (( ++POS )); local IFS=$US; alts+=("${terms[*]}"); unset IFS; terms=() ;;
      ':') (( ++POS )); local IFS=$US; alts+=("${terms[*]}"); unset IFS; break ;;
      *) perr "expected '&', '|' or ':' after the pattern (a rule is MATCH:ACTION)" "$POS" ;;
    esac
  done
  # ACTIONS
  local apos vpos kind val
  while :; do
    apos=$POS
    read_word ',:'
    if [[ ${SRC:POS:1} == ':' ]]; then
      (( WQUOTED )) && perr "an action kind can't be quoted" "$apos"
      [[ -n $WORD ]] || perr "missing action kind before ':'" "$POS"
      kind=${WORD,,}
      case $kind in
        key|type|exec|i3|sleep) ;;
        *) perr "unknown action kind '$WORD' (key, type, exec, i3, sleep, none)" "$apos" ;;
      esac
      (( ++POS )); vpos=$POS
      read_word ','
      val=$WORD
      [[ -n $val ]] || perr "empty value after '$kind:'" "$vpos"
    else
      [[ -n $WORD || $WQUOTED == 1 ]] || perr "expected an action" "$apos"
      vpos=$apos
      if (( ! WQUOTED )) && [[ ${WORD,,} == @(none|pass) ]]; then kind=none val=''; else kind=key val=$WORD; fi
    fi
    case $kind in
      key)   parse_chord "$val" "$vpos"; val=$REPLY ;;
      sleep) parse_sleep "$val" "$vpos"; val=$REPLY ;;
    esac
    acts+=("$kind$GS$val")
    [[ ${SRC:POS:1} == ',' ]] || break
    (( ++POS ))
  done
  local IFS=$RS
  RULE_MATCH+=("${alts[*]}") RULE_ACT+=("${acts[*]}")
  unset IFS
  RULE_SRC+=("${SRC:start:POS-start}")
}

# parse_chord CHORD COLUMN — validate a key chord, REPLY = the xdotool form (ctrl+shift+v)
parse_chord() {
  local s=$1 col=$2 key rest part k joined=''
  local -a mods=()
  local seen=' '
  if [[ $s == [-+] ]]; then
    key=$s rest=''
  elif (( ${#s} >= 2 )) && [[ ${s: -1} == [-+] && ${s: -2:1} == [-+] ]]; then
    key=${s: -1} rest=${s:0:${#s}-2}                    # ctrl-- / ctrl-+ : the key is - or +
    [[ -n $rest ]] || perr "missing modifier before '${s: -2:1}' in '$s'" "$col"
  elif [[ $s == *[-+] ]]; then
    perr "missing key after '${s: -1}' in '$s'" "$col"
  else
    key=${s##*[-+]}
    if [[ $s == *[-+]* ]]; then
      rest=${s%[-+]*}
      [[ -n $rest ]] || perr "missing modifier before the key in '$s'" "$col"
    else
      rest=''
    fi
  fi
  while [[ -n $rest ]]; do
    part=${rest%%[-+]*}
    if [[ $rest == *[-+]* ]]; then rest=${rest#*[-+]}; [[ -n $rest ]] || perr "empty modifier in '$s'" "$col"; else rest=''; fi
    [[ -n $part ]] || perr "empty modifier in '$s'" "$col"
    mod_name "$part" || perr "unknown modifier '$part' in '$s' (ctrl, shift, alt, super, hyper, meta, altgr)" "$col"
    [[ $seen == *" $REPLY "* ]] && perr "modifier '$part' given twice in '$s'" "$col"
    seen+="$REPLY " mods+=("$REPLY")
  done
  key_name "$key" || perr "unknown key '$key' in '$s' (a character, a name like esc/enter/tab, or an X keysym: see xev)" "$col"
  k=$REPLY
  (( ${#mods[@]} )) && printf -v joined '%s+' "${mods[@]}"
  REPLY=$joined$k
}

mod_name() {
  case ${1,,} in
    ctrl|control|ctl)            REPLY=ctrl ;;
    shift)                       REPLY='shift' ;;
    alt)                         REPLY=alt ;;
    super|win|windows|cmd|logo)  REPLY=super ;;
    meta)                        REPLY=meta ;;
    hyper)                       hyper_keysym ;;
    altgr)                       REPLY=ISO_Level3_Shift ;;
    *) return 1 ;;
  esac
}

HYPER_SYM=''
hyper_keysym() {   # the Hyper keysym that carries a modifier here (xmodmap -pm), else Hyper_L
  if [[ -z $HYPER_SYM ]]; then
    HYPER_SYM=Hyper_L
    if command -v xmodmap >/dev/null 2>&1; then
      local mm; mm=$(xmodmap -pm 2>/dev/null) || mm=''
      [[ $mm != *Hyper_L* && $mm == *Hyper_R* ]] && HYPER_SYM=Hyper_R
    fi
  fi
  REPLY=$HYPER_SYM
}

key_name() {   # key_name KEY — REPLY = X keysym, or return 1
  local k=$1 lk=${1,,} cp
  if (( ${#k} == 1 )); then
    if [[ $k == [A-Za-z0-9] ]]; then REPLY=$k; return 0; fi
    if [[ -n ${PUNCT[$k]+x} ]]; then REPLY=${PUNCT[$k]}; return 0; fi
    printf -v cp '%d' "'$k"
    (( cp > 127 )) || return 1
    printf -v REPLY 'U%04X' "$cp"; return 0
  fi
  case $lk in
    esc|escape)            REPLY=Escape ;;
    enter|return|ret|cr)   REPLY=Return ;;
    tab)                   REPLY=Tab ;;
    space|spc)             REPLY=space ;;
    bs|backspace)          REPLY=BackSpace ;;
    del|delete)            REPLY=Delete ;;
    ins|insert)            REPLY=Insert ;;
    home)                  REPLY=Home ;;
    end)                   REPLY=End ;;
    pgup|pageup|prior)     REPLY=Prior ;;
    pgdn|pagedown|next)    REPLY=Next ;;
    up)                    REPLY=Up ;;
    down)                  REPLY=Down ;;
    left)                  REPLY=Left ;;
    right)                 REPLY=Right ;;
    menu)                  REPLY=Menu ;;
    print|prtsc)           REPLY=Print ;;
    caps|capslock)         REPLY=Caps_Lock ;;
    shift)                 REPLY=Shift_L ;;     # a modifier on its own
    ctrl|control)          REPLY=Control_L ;;
    alt)                   REPLY=Alt_L ;;
    super|win)             REPLY=Super_L ;;
    f[1-9]|f[12][0-9]|f3[0-5]) REPLY=F${lk#f} ;;
    *) keysym_lookup "$k" ;;
  esac
}

KEYSYMS_LOADED=0 KEYSYMS_OK=0
declare -A KS=() KS_LC=()
load_keysyms() {   # X keysym names from the X11 headers (xorgproto), when installed
  (( KEYSYMS_LOADED )) && return 0
  KEYSYMS_LOADED=1
  local h=/usr/include/X11 n l
  [[ -r $h/keysymdef.h ]] || return 0
  while read -r n; do
    KS[$n]=1 l=${n,,}
    if [[ -z ${KS_LC[$l]+x} ]]; then KS_LC[$l]=$n; else KS_LC[$l]=''; fi   # '' = differs only by case
  done < <(sed -n 's/^#define XK_\([A-Za-z0-9_]*\)[[:space:]].*/\1/p' "$h/keysymdef.h"
           [[ -r $h/XF86keysym.h ]] && sed -n 's/^#define XF86XK_\([A-Za-z0-9_]*\)[[:space:]].*/XF86\1/p' "$h/XF86keysym.h")
  KEYSYMS_OK=1
}

keysym_lookup() {
  local k=$1 c
  if [[ $k =~ ^0x[0-9A-Fa-f]{1,8}$ || $k =~ ^U[0-9A-Fa-f]{4,6}$ ]]; then REPLY=$k; return 0; fi
  [[ $k =~ ^[A-Za-z0-9_]+$ ]] || return 1
  load_keysyms
  if (( ! KEYSYMS_OK )); then REPLY=$k; return 0; fi     # no headers here: let xdotool judge
  if [[ -n ${KS[$k]+x} ]]; then REPLY=$k; return 0; fi
  c=${KS_LC[${k,,}]-}
  [[ -n $c ]] || return 1
  REPLY=$c
}

parse_sleep() {   # parse_sleep VALUE COLUMN — REPLY = seconds for sleep(1)
  local v=${1,,} n unit int frac
  [[ $v =~ ^([0-9]+(\.[0-9]+)?|\.[0-9]+)(ms|s)?$ ]] || perr "sleep takes a number, optionally with ms or s (sleep:150ms, sleep:0.2)" "$2"
  n=${BASH_REMATCH[1]} unit=${BASH_REMATCH[3]:-s}
  if [[ $unit == ms ]]; then
    [[ $n == +([0-9]) ]] || perr "milliseconds must be a whole number (sleep:150ms)" "$2"
    n=$(( 10#$n ))
    (( n <= 10000 )) || perr "sleep is limited to 10 s" "$2"
    printf -v REPLY '%d.%03d' $(( n / 1000 )) $(( n % 1000 ))
  else
    int=${n%%.*} frac=''
    [[ $n == *.* ]] && frac=${n#*.}
    int=$(( 10#${int:-0} ))
    if (( int > 10 )) || { (( int == 10 )) && [[ $frac == *[1-9]* ]]; }; then perr "sleep is limited to 10 s" "$2"; fi
    REPLY=$int${frac:+.$frac}
  fi
}

# ---------------------------------------------------------------------------------------- context
CTX_WIN='' CTX_CLASS='' CTX_INSTANCE='' CTX_TITLE='' CTX_PID='' CTX_PROCS_DONE=0
CTX_CHAIN=() CTX_CMDS=() CTX_NOTES=()
# One entry per terminal that could be the focused one, values joined by US
CAND_CHAIN=() CAND_CMDS=()

ctx_load() {
  if [[ -n ${CTXKEY_FAKE:-} ]]; then          # test hook: a made-up window, never acts
    CTX_WIN=${CTXKEY_FAKE_WINDOW:-1} CTX_CLASS=${CTXKEY_FAKE_CLASS:-} CTX_INSTANCE=${CTXKEY_FAKE_INSTANCE:-}
    CTX_TITLE=${CTXKEY_FAKE_TITLE:-} CTX_PID=''
    if [[ -n ${CTXKEY_FAKE_PID:-} ]]; then         # real process tree under this pid (tests: tmux)
      CTX_PID=$CTXKEY_FAKE_PID
    else
      read -ra CTX_CHAIN <<<"${CTXKEY_FAKE_CHAIN:-}"
      (( ${#CTX_CHAIN[@]} )) && CTX_CMDS=("${CTX_CHAIN[-1]}")
      CTX_PROCS_DONE=1
    fi
    return 0
  fi
  command -v xdotool >/dev/null 2>&1 || die 3 "xdotool is not installed"
  command -v xprop >/dev/null 2>&1 || die 3 "xprop is not installed"
  [[ -n ${DISPLAY:-} ]] || die 3 "no X display (DISPLAY is not set)"
  if [[ -n $opt_window ]]; then CTX_WIN=$opt_window
  else CTX_WIN=$(xdotool getactivewindow 2>/dev/null) || CTX_WIN=''
  fi
  if [[ ! $CTX_WIN =~ ^[0-9]+$ ]]; then CTX_WIN=''; CTX_NOTES+=("no focused window"); CTX_PROCS_DONE=1; return 0; fi
  local wmc
  wmc=$(xprop -id "$CTX_WIN" -notype WM_CLASS 2>/dev/null) || wmc=''
  if [[ $wmc =~ =\ \"(([^\"\\]|\\.)*)\",\ \"(([^\"\\]|\\.)*)\" ]]; then
    CTX_INSTANCE=${BASH_REMATCH[1]} CTX_CLASS=${BASH_REMATCH[3]}
    CTX_INSTANCE=${CTX_INSTANCE//\\\"/\"} CTX_CLASS=${CTX_CLASS//\\\"/\"}
  fi
  CTX_TITLE=$(xdotool getwindowname "$CTX_WIN" 2>/dev/null) || CTX_TITLE=''
  CTX_PID=$(xdotool getwindowpid "$CTX_WIN" 2>/dev/null) || CTX_PID=''
}

# The program "in front" of a terminal is the leader of its tty's foreground process group.
# A window's process can own several ttys (windows or tabs of one terminal process). The focused
# one is identified by, in order:
#   1. WINDOWID, which terminals set for their programs: it names the X window
#   2. tmux, which knows whether its client has the focus (focus-events on)
# Whatever is left stays a candidate, and a rule must match all candidates (see rule_matches).
declare -A P_COMM=() P_TTY=() P_TPGID=() P_PGID=() P_KIDS=() P_GROUP=()

ps_load() {
  local p pp pg tp t c
  while read -r p pp pg tp t c; do
    P_COMM[$p]=$c P_TTY[$p]=$t P_TPGID[$p]=$tp P_PGID[$p]=$pg
    P_KIDS[$pp]+="$p " P_GROUP[$pg]+="$p "
  done < <(ps -e -o pid=,ppid=,pgid=,tpgid=,tty=,comm= 2>/dev/null)
}

# env_of PID NAME — REPLY = the value in that process's environment, or return 1
env_of() {
  local -a vars=()
  local v
  REPLY=''
  { mapfile -d '' -t vars <"/proc/$1/environ"; } 2>/dev/null || return 1
  for v in "${vars[@]}"; do
    [[ $v == "$2="* ]] && { REPLY=${v#*=}; return 0; }
  done
  return 1
}

# window_of PID — REPLY = its WINDOWID in decimal, or return 1
window_of() {
  env_of "$1" WINDOWID || return 1
  if [[ $REPLY =~ ^0[xX][0-9a-fA-F]+$ ]]; then REPLY=$(( 16#${REPLY:2} ))
  elif [[ ! $REPLY =~ ^[0-9]+$ ]]; then return 1
  fi
}

# leader_of PID — REPLY = the foreground program on PID's tty, or return 1
leader_of() {
  local g=${P_TPGID[$1]:--1} member
  (( g > 0 )) || return 1
  if [[ -n ${P_COMM[$g]+x} ]]; then REPLY=$g; return 0; fi
  for member in ${P_GROUP[$g]:-}; do REPLY=$member; return 0; done
  return 1
}

# ttys_below OWN_TTY PID... — TTY_TOPS = the first process on each other tty below these processes.
# Does not look below those ttys, nor into other jobs on OWN_TTY.
ttys_below() {
  local own=$1 p c t i=0
  shift
  local -a queue=("$@")
  local -A seen=()
  TTY_TOPS=()
  while (( i < ${#queue[@]} )); do
    p=${queue[i]}; (( ++i ))
    for c in ${P_KIDS[$p]:-}; do
      t=${P_TTY[$c]:-?}
      if [[ $t == '?' ]]; then queue+=("$c")
      elif [[ $t == "$own" ]]; then
        [[ ${P_PGID[$c]} == "${P_PGID[$p]}" || ${P_TTY[$p]:-?} == '?' ]] && queue+=("$c")
      elif [[ -z ${seen[$t]-} ]]; then seen[$t]=1; TTY_TOPS+=("$c")
      fi
    done
  done
}

# walk PID DEPTH [NAME] — add the program in front on PID's tty to W_CHAIN and W_CMDS, then what
# runs inside it: a tmux pane, or a terminal of its own (sudo, script, nvim's :terminal).
# NAME replaces the program's process name.
walk() {
  local pid=$1 depth=$2 name=${3:-} lead outer top
  leader_of "$pid" || { [[ -n $name ]] && W_CHAIN+=("$name") W_CMDS+=("$name"); return 0; }
  lead=$REPLY
  if [[ ${P_COMM[$lead]} == 'tmux: client' || ${P_COMM[$lead]} == tmux ]]; then
    W_CHAIN+=(tmux)
    if (( depth < 5 )) && tmux_client "$lead"; then
      walk "$TMUX_PANE_PID" $(( depth + 1 )) "$TMUX_PANE_CMD"
    else
      W_CMDS+=(tmux)
    fi
    return 0
  fi
  name=${name:-${P_COMM[$lead]}}
  W_CHAIN+=("$name") W_CMDS+=("$name")
  (( depth < 5 )) || return 0
  outer=''; window_of "$pid" && outer=$REPLY
  local -a group=() TTY_TOPS=()
  read -ra group <<<"${P_GROUP[${P_PGID[$lead]}]}"
  ttys_below "${P_TTY[$lead]}" "${group[@]}"
  for top in "${TTY_TOPS[@]}"; do
    # another terminal emulator started from here has its own window
    window_of "$top" && [[ -n $outer && $REPLY != "$outer" ]] && continue
    walk "$top" $(( depth + 1 ))
  done
}

ctx_procs() {
  (( CTX_PROCS_DONE )) && return 0
  CTX_PROCS_DONE=1
  [[ $CTX_PID =~ ^[1-9][0-9]*$ ]] || return 0
  ps_load
  [[ -n ${P_COMM[$CTX_PID]+x} ]] || return 0
  local top lead
  local -a TTY_TOPS=() tops=() hit=() rest=()
  ttys_below "${P_TTY[$CTX_PID]}" "$CTX_PID"
  tops=("${TTY_TOPS[@]}")
  if (( ${#tops[@]} > 1 )) && [[ -n $CTX_WIN ]]; then
    for top in "${tops[@]}"; do window_of "$top" && (( REPLY == CTX_WIN )) && hit+=("$top"); done
    (( ${#hit[@]} )) && tops=("${hit[@]}")
  fi
  if (( ${#tops[@]} > 1 )); then
    hit=()
    for top in "${tops[@]}"; do
      TMUX_FOCUS=unknown
      leader_of "$top" && lead=$REPLY && [[ ${P_COMM[$lead]} == tmux* ]] && tmux_client "$lead"
      case $TMUX_FOCUS in
        yes) hit+=("$top") rest+=("$top") ;;
        unknown) rest+=("$top") ;;
      esac
    done
    if (( ${#hit[@]} == 1 )); then tops=("${hit[@]}")
    elif (( ${#rest[@]} )); then tops=("${rest[@]}")
    fi
  fi
  for top in "${tops[@]}"; do
    local -a W_CHAIN=() W_CMDS=()
    walk "$top" 0
    (( ${#W_CHAIN[@]} )) || continue
    local IFS=$US
    CAND_CHAIN+=("${W_CHAIN[*]}") CAND_CMDS+=("${W_CMDS[*]}")
    unset IFS
  done
  (( ${#CAND_CHAIN[@]} > 1 )) && CTX_NOTES+=("${#CAND_CHAIN[@]} terminals could be the focused one (tabs of one window): a rule must match all of them")
  use_cand 0
}

# use_cand INDEX — the rules now see this candidate
use_cand() {
  [[ -n ${CAND_CHAIN[$1]+x} ]] || return 0
  split CTX_CHAIN "$US" "${CAND_CHAIN[$1]}"
  split CTX_CMDS "$US" "${CAND_CMDS[$1]}"
}

# REPLY = the innermost program, empty when the candidates differ
cmd_name() {
  local i last=''
  REPLY=''
  (( ${#CTX_CMDS[@]} )) && REPLY=${CTX_CMDS[-1]}
  for (( i = 0; i < ${#CAND_CMDS[@]}; i++ )); do
    last=${CAND_CMDS[i]##*"$US"}
    [[ $last == "$REPLY" ]] || { REPLY=''; return 0; }
  done
}

# tmux_client CLIENT_PID — ask the client's server about it. Sets TMUX_PANE_PID and TMUX_PANE_CMD
# (its active pane) and TMUX_FOCUS (yes, no, unknown). Return 1 when there is no answer.
tmux_client() {
  TMUX_PANE_PID='' TMUX_PANE_CMD='' TMUX_FOCUS=unknown
  command -v tmux >/dev/null 2>&1 || return 1
  local -a argv=() sock=()
  local i tty="/dev/${P_TTY[$1]}" dir='' ct ppid pcmd events flags feat
  { mapfile -d '' -t argv <"/proc/$1/cmdline"; } 2>/dev/null || return 1
  for (( i = 1; i < ${#argv[@]}; i++ )); do
    case ${argv[i]} in
      -L|-S) sock=("${argv[i]}" "${argv[i+1]:-}"); (( ++i )) ;;
      -L?*|-S?*) sock=("${argv[i]:0:2}" "${argv[i]:2}") ;;
      -c|-f|-T) (( ++i )) ;;
      -*) ;;
      *) break ;;
    esac
  done
  if (( ! ${#sock[@]} )) && env_of "$1" TMUX && [[ -n $REPLY ]]; then sock=(-S "${REPLY%%,*}"); fi
  env_of "$1" TMUX_TMPDIR && dir=$REPLY
  while IFS=$'\t' read -r ct ppid pcmd events flags feat; do
    [[ $ct == "$tty" ]] || continue
    TMUX_PANE_PID=$ppid TMUX_PANE_CMD=${pcmd#=}
    if [[ $events == =@(1|on) && ,$feat, == *,focus,* ]]; then
      if [[ ,${flags#=}, == *,focused,* ]]; then TMUX_FOCUS=yes; else TMUX_FOCUS=no; fi
    fi
    return 0
  done < <(unset TMUX; [[ -n $dir ]] && export TMUX_TMPDIR=$dir
           tmux "${sock[@]}" list-clients -F $'#{client_tty}\t#{pane_pid}\t=#{pane_current_command}\t=#{focus-events}\t=#{client_flags}\t,#{client_termfeatures},' 2>/dev/null)
  return 1
}

# ---------------------------------------------------------------------------------------- matching
split() {   # split ARRAY SEPARATOR STRING
  local -n _out=$1
  local _d=$2 _s=$3
  _out=()
  while [[ $_s == *"$_d"* ]]; do _out+=("${_s%%"$_d"*}"); _s=${_s#*"$_d"}; done
  _out+=("$_s")
}

# shellcheck disable=SC2053  # $pat is a glob on purpose
match1() { if [[ $op == '~' ]]; then [[ $1 =~ $pat ]]; else [[ $1 == $pat ]]; fi; }   # uses op, pat
match_any() { local v; for v in "$@"; do match1 "$v" && return 0; done; return 1; }

term_true() {   # term_true FIELD OP PATTERN (nocasematch is on)
  local field=$1 op=$2 pat=$3
  case $field in
    class)    match1 "$CTX_CLASS" ;;
    instance) match1 "$CTX_INSTANCE" ;;
    title)    match1 "$CTX_TITLE" ;;
    cmd)      ctx_procs; match_any "${CTX_CMDS[@]}" ;;
    proc)     ctx_procs; match_any "${CTX_CHAIN[@]}" ;;
    auto)
      [[ $pat == '*' ]] && return 0                  # bare *: every window, also none
      match_any "$CTX_CLASS" "$CTX_INSTANCE" && return 0
      ctx_procs; match_any "${CTX_CHAIN[@]}" ;;
  esac
}

# rule_matches INDEX — true when the rule holds for every terminal that could be the focused one
rule_matches() {
  local c=0
  use_cand 0
  while :; do
    rule_holds "$1" || return 1
    (( ++c < ${#CAND_CHAIN[@]} )) || return 0
    use_cand "$c"
  done
}

# rule_holds INDEX
rule_holds() {
  local alt term r ok
  local -a alts terms tp
  split alts "$RS" "${RULE_MATCH[$1]}"
  for alt in "${alts[@]}"; do
    split terms "$US" "$alt"
    ok=1
    for term in "${terms[@]}"; do
      split tp "$GS" "$term"
      if term_true "${tp[1]}" "${tp[2]}" "${tp[3]}"; then r=1; else r=0; fi
      (( tp[0] )) && r=$(( 1 - r ))
      (( r )) || { ok=0; break; }
    done
    (( ok )) && return 0
  done
  return 1
}

find_rule() {   # MATCHED = index of the first matching rule, or -1
  local i
  MATCHED=-1
  shopt -s nocasematch
  for (( i = 0; i < ${#RULE_SRC[@]}; i++ )); do
    if rule_matches "$i"; then MATCHED=$i; break; fi
  done
  shopt -u nocasematch
}

# ---------------------------------------------------------------------------------------- display
qv() { if [[ $1 =~ ^[A-Za-z0-9_.*?@+/%^-]+$ ]]; then REPLY=$1; else REPLY="'${1//\'/\'\\\'\'}'"; fi; }

fmt_match() {   # REPLY = rule INDEX's match, normalized
  local alt term out='' a
  local -a alts terms tp parts
  split alts "$RS" "${RULE_MATCH[$1]}"
  for alt in "${alts[@]}"; do
    split terms "$US" "$alt"
    parts=()
    for term in "${terms[@]}"; do
      split tp "$GS" "$term"
      qv "${tp[3]}"; a=$REPLY
      [[ ${tp[1]} == auto ]] || a=${tp[1]}${tp[2]}$a
      (( tp[0] )) && a="!$a"
      parts+=("$a")
    done
    a=${parts[0]}; for term in "${parts[@]:1}"; do a+=" & $term"; done
    out+=${out:+ | }$a
  done
  REPLY=$out
}

fmt_actions() {
  local act out=''
  local -a acts tp
  split acts "$RS" "${RULE_ACT[$1]}"
  for act in "${acts[@]}"; do
    split tp "$GS" "$act"
    case ${tp[0]} in
      none) out+=${out:+, }none ;;
      key|sleep) out+=${out:+, }${tp[0]}:${tp[1]} ;;
      *) qv "${tp[1]}"; out+=${out:+, }${tp[0]}:$REPLY ;;
    esac
  done
  REPLY=$out
}

print_rules() {
  local i m
  for (( i = 0; i < ${#RULE_SRC[@]}; i++ )); do
    fmt_match "$i"; m=$REPLY
    fmt_actions "$i"
    printf 'rule %d: %s => %s\n' "$(( i + 1 ))" "$m" "$REPLY"
  done
}

warn_unreachable() {   # a catch-all rule (bare *) that is not the last one
  local i alt
  local -a alts tp
  for (( i = 0; i < ${#RULE_SRC[@]} - 1; i++ )); do
    split alts "$RS" "${RULE_MATCH[$i]}"
    for alt in "${alts[@]}"; do
      [[ $alt == *"$US"* ]] && continue
      split tp "$GS" "$alt"
      if (( ! tp[0] )) && [[ ${tp[1]} == auto && ${tp[3]} == '*' ]]; then
        warn "rule $(( i + 1 )) matches every window: the rules after it never run"; return 0
      fi
    done
  done
}

print_context() {
  ctx_procs
  local x
  if [[ -n $CTX_WIN ]]; then printf 'window:    0x%x (%d)\n' "$CTX_WIN" "$CTX_WIN"; else printf 'window:    none\n'; fi
  printf 'class:     %s\ninstance:  %s\ntitle:     %s\npid:       %s\n' \
    "$CTX_CLASS" "$CTX_INSTANCE" "$CTX_TITLE" "${CTX_PID:--}"
  local chain='' cmds='' one i=0
  while :; do
    use_cand "$i"
    one=''; for x in "${CTX_CHAIN[@]}"; do one+=${one:+ > }$x; done
    chain+=${chain:+ | }$one cmds+=${cmds:+ | }${CTX_CMDS[*]-}
    (( ++i < ${#CAND_CHAIN[@]} )) || break
  done
  printf 'proc:      %s\ncmd:       %s\n' "${chain:--}" "${cmds:--}"
  for x in "${CTX_NOTES[@]}"; do printf 'note:      %s\n' "$x"; done
}

# ---------------------------------------------------------------------------------------- actions
run_actions() {   # run_actions INDEX — exit status 0, or 1 with FAILED set
  local act kind val
  local -a acts tp keys=()
  FAILED=''
  cmd_name; local cmd=$REPLY
  split acts "$RS" "${RULE_ACT[$1]}"
  for act in "${acts[@]}" "$GS"; do                     # trailing sentinel flushes the keys
    split tp "$GS" "$act"
    kind=${tp[0]} val=${tp[1]-}
    if [[ $kind != key ]] && (( ${#keys[@]} )); then
      xdotool key --delay "$opt_key_delay" -- "${keys[@]}" || { FAILED="xdotool key ${keys[*]}"; return 1; }
      keys=()
    fi
    case $kind in
      key)   keys+=("$val") ;;
      type)  xdotool type --delay "$opt_key_delay" -- "$val" || { FAILED="xdotool type"; return 1; } ;;
      exec)  CTXKEY_WINDOW=$CTX_WIN CTXKEY_CLASS=$CTX_CLASS CTXKEY_INSTANCE=$CTX_INSTANCE \
               CTXKEY_TITLE=$CTX_TITLE CTXKEY_CMD=$cmd bash -c "$val" </dev/null \
               || { FAILED="exec: $val"; return 1; } ;;
      i3)    i3-msg -q -- "$val" >/dev/null || { FAILED="i3: $val"; return 1; } ;;
      sleep) sleep "$val" ;;
      none|'') ;;
    esac
  done
  return 0
}

# ---------------------------------------------------------------------------------------- main
num_opt() { [[ $2 =~ ^[0-9]+$ ]] || die 2 "$1 takes a whole number of milliseconds, not '$2'"; }

args=()
while (( $# )); do
  case $1 in
    -[a-zA-Z][a-zA-Z]*)             # -nv -> -n -v
      cluster=${1#-} split_flags=()
      for (( j = 0; j < ${#cluster}; j++ )); do split_flags+=("-${cluster:j:1}"); done
      shift; set -- "${split_flags[@]}" "$@"; continue ;;
    -n|--dry-run)   opt_dry=1 ;;
    -c|--check)     opt_check=1 ;;
    -x|--context)   opt_context=1 ;;
    -v|--verbose)   opt_verbose=1 ;;
    --notify)       opt_notify=on ;;
    --no-notify)    opt_notify=off ;;
    -w|--window)    (( $# > 1 )) || die 2 "$1 needs a window id"; opt_window=$2; shift ;;
    --window=*)     opt_window=${1#*=} ;;
    -d|--delay)     (( $# > 1 )) || die 2 "$1 needs milliseconds"; num_opt "$1" "$2"; opt_delay=$2; shift ;;
    --delay=*)      num_opt --delay "${1#*=}"; opt_delay=${1#*=} ;;
    --key-delay)    (( $# > 1 )) || die 2 "$1 needs milliseconds"; num_opt "$1" "$2"; opt_key_delay=$2; shift ;;
    --key-delay=*)  num_opt --key-delay "${1#*=}"; opt_key_delay=${1#*=} ;;
    -h|--help)      usage; exit 0 ;;
    -V|--version)   printf '%s %s\n' "$PROG" "$VERSION"; exit 0 ;;
    --)             shift; args+=("$@"); break ;;
    -?*)            die 2 "unknown option '$1' (see --help)" ;;
    *)              args+=("$1") ;;
  esac
  shift
done

if [[ -n $opt_window ]]; then
  if [[ $opt_window =~ ^0[xX][0-9a-fA-F]+$ ]]; then opt_window=$(( 16#${opt_window:2} ))
  elif [[ ! $opt_window =~ ^[0-9]+$ ]]; then die 2 "--window takes a decimal or 0x hex window id, not '$opt_window'"
  fi
fi

(( ${#args[@]} || opt_context )) || { printf 'usage: %s [OPTIONS] RULES...   (--help for more)\n' "$PROG" >&2; exit 2; }
for (( argi = 0; argi < ${#args[@]}; argi++ )); do parse_spec "${args[argi]}" "$(( argi + 1 ))"; done

if (( opt_check )); then print_rules; warn_unreachable; exit 0; fi

ctx_load
[[ -n ${CTXKEY_FAKE:-} ]] && opt_dry=1

if (( opt_context )); then
  print_context
  if (( ${#RULE_SRC[@]} )); then
    find_rule
    if (( MATCHED < 0 )); then printf 'match:     none\n'; exit 1; fi
    fmt_actions "$MATCHED"; printf 'match:     rule %d (%s) => %s\n' "$(( MATCHED + 1 ))" "${RULE_SRC[MATCHED]}" "$REPLY"
  fi
  exit 0
fi

find_rule
if (( MATCHED < 0 )); then
  log "no rule matches class='$CTX_CLASS' instance='$CTX_INSTANCE' cmd='${CTX_CMDS[*]-}'"
  (( opt_dry )) && printf 'match: none\n'
  cmd_name
  [[ $opt_notify == on ]] && notify "$PROG" "no rule for ${CTX_CLASS:-this window}${REPLY:+ / $REPLY}"
  exit 1
fi
fmt_actions "$MATCHED"
log "rule $(( MATCHED + 1 )) (${RULE_SRC[MATCHED]}) => $REPLY  [class='$CTX_CLASS' cmd='${CTX_CMDS[*]-}']"
if (( opt_dry )); then
  printf 'match: rule %d (%s) => %s\n' "$(( MATCHED + 1 ))" "${RULE_SRC[MATCHED]}" "$REPLY"
  exit 0
fi

# one run at a time: a quick second press waits for the first one's keys
if command -v flock >/dev/null 2>&1; then
  exec {lockfd}>"${XDG_RUNTIME_DIR:-/tmp}/context-key.$UID.lock" && flock -w 2 "$lockfd" || warn "could not take the lock, going on"
fi
(( opt_delay )) && sleep "$(printf '%d.%03d' $(( opt_delay / 1000 )) $(( opt_delay % 1000 )))"
run_actions "$MATCHED" || die 4 "action failed: $FAILED"
exit 0
