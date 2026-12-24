#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 kargayerde
#
# One key, a different action depending on the focused window and the program running in it.
# Rule grammar, options and config file: i3-context-keys.1

set -uo pipefail
shopt -s extglob

readonly PROG=${0##*/} VERSION=1.4.0

if (( BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] < 404 )); then
  printf '%s: needs Bash 4.4 or newer, this is %s\n' "$PROG" "$BASH_VERSION" >&2
  exit 3
fi

# Parsed rules are stored as strings joined by control characters, which the parser rejects in rules.
readonly LIST_SEP=$'\x1e' ITEM_SEP=$'\x1f' PART_SEP=$'\x1d'

declare -A PUNCTUATION_KEYSYMS=(
  [' ']=space ['!']=exclam ['"']=quotedbl ['#']=numbersign ['$']=dollar ['%']=percent ['&']=ampersand
  ["'"]=apostrophe ['(']=parenleft [')']=parenright ['*']=asterisk ['+']=plus [',']=comma ['-']=minus
  ['.']=period ['/']=slash [':']=colon [';']=semicolon ['<']=less ['=']=equal ['>']=greater ['?']=question
  ['@']=at ['[']=bracketleft ['\']=backslash [']']=bracketright ['^']=asciicircum ['_']=underscore
  ['`']=grave ['{']=braceleft ['|']=bar ['}']=braceright ['~']=asciitilde
)

opt_dry_run=0 opt_check=0 opt_context=0 opt_verbose=0 opt_notify=auto
opt_window='' opt_wait=0 opt_delay=0 opt_key_delay=12 opt_keep_modifiers=0
opt_bind='' opt_config=''
RULE_ARGS=()

usage() {
  cat <<EOF
Usage: $PROG [OPTIONS] RULES...
       $PROG [OPTIONS] --bind NAME
       $PROG --context [--wait SECONDS]

Runs the actions of the first rule that matches the focused window.

Rules are MATCH:ACTION, separated by spaces:
  MATCH    nvim  *  class=X  instance=X  title=X  url=X  workspace=X  floating=yes
           cmd=X  proc=X  args=X  cwd=X  mode=X (of Neovim)
           = takes a glob, ~ a regex; combine with & (and), | (or), ! (not)
  ACTION   ctrl-shift-v  type:TEXT  exec:COMMAND  i3:COMMAND  sleep:150ms  none
           chain with a comma

Options:
  -b, --bind NAME      use the rules called NAME in the config file
      --config FILE    config file (default: i3-context-keys.conf next to the script,
                       else ~/.config/i3-context-keys/config)
  -x, --context        show the focused window as rules see it, and suggest rules
      --wait SECONDS   wait before looking at the focused window
  -c, --check          validate RULES, --bind NAME, or else the whole config file
      --check-deps     show which required and optional tools are installed
  -n, --dry-run        show which rule matches, but do nothing
  -w, --window ID      use this window instead of the focused one
  -d, --delay MS       wait before acting
      --key-delay MS   delay between keys (default 12)
      --keep-modifiers don't release the modifiers you hold while sending keys
      --notify         also notify when no rule matches
      --no-notify      never notify
  -v, --verbose        log the decision to stderr
  -h, --help           show this help
  -V, --version        show the version

Examples:
  $PROG 'nvim:p  ghostty|urxvt:ctrl-shift-v  *:ctrl-v'
  $PROG --bind paste
  $PROG --context --wait 3

The man page i3-context-keys.1 has the full grammar, config format and exit codes.
EOF
}

notify() {
  is_installed notify-send || return 0
  notify-send -a "$PROG" -h string:x-dunst-stack-tag:i3-context-keys "$@" >/dev/null 2>&1 || true
}

notify_error() {
  if [[ $opt_notify == on || ( $opt_notify == auto && ! -t 2 ) ]]; then notify -u critical "$@"; fi
}

die() {
  local exit_code=$1 message=$2
  printf '%s: %s\n' "$PROG" "$message" >&2
  notify_error "$PROG" "$message"
  exit "$exit_code"
}

warn() { printf '%s: warning: %s\n' "$PROG" "$1" >&2; }

log() {
  if (( opt_verbose )); then printf '%s: %s\n' "$PROG" "$1" >&2; fi
}

# join and split return through REPLY and an array name to avoid a subshell per call.
join() {
  local IFS=$1
  shift
  REPLY="$*"
}

split() {
  local -n _parts=$1
  local _separator=$2 _rest=$3
  _parts=()
  while [[ $_rest == *"$_separator"* ]]; do
    _parts+=("${_rest%%"$_separator"*}")
    _rest=${_rest#*"$_separator"}
  done
  _parts+=("$_rest")
}

milliseconds_to_seconds() { printf -v REPLY '%d.%03d' $(( $1 / 1000 )) $(( $1 % 1000 )); }

# ---- Rule parser ----

# RULE_MATCHES: alternatives joined by LIST_SEP, their terms by ITEM_SEP,
#               and each term's negated, field, operator, pattern by PART_SEP
# RULE_ACTIONS: actions joined by LIST_SEP, and each action's kind, value by PART_SEP
# GROUP_MATCHES: like RULE_MATCHES, by group name
RULE_MATCHES=() RULE_ACTIONS=() RULE_SOURCES=()
declare -A GROUP_MATCHES=()

INPUT='' INPUT_LENGTH=0 INPUT_LOCATION='' CURSOR=0
WORD='' WORD_QUOTED=0

rule_error() {
  local message=$1 column=$2
  local where="$INPUT_LOCATION, column $(( column + 1 ))"
  printf '%s: %s: %s\n' "$PROG" "$where" "$message" >&2
  printf '  %s\n  %*s^\n' "${INPUT//[$'\t\n\r']/ }" "$column" '' >&2
  notify_error "$PROG: rule error" "$where: $message"
  exit 2
}

read_single_quoted() {
  local start=$CURSOR
  (( ++CURSOR ))
  while (( CURSOR < INPUT_LENGTH )) && [[ ${INPUT:CURSOR:1} != "'" ]]; do
    WORD+=${INPUT:CURSOR:1}
    (( ++CURSOR ))
  done
  (( CURSOR < INPUT_LENGTH )) || rule_error "unterminated single quote" "$start"
  (( ++CURSOR ))
}

read_double_quoted() {
  local start=$CURSOR char
  (( ++CURSOR ))
  while (( CURSOR < INPUT_LENGTH )); do
    char=${INPUT:CURSOR:1}
    [[ $char == '"' ]] && break
    if [[ $char == \\ ]]; then
      (( ++CURSOR ))
      (( CURSOR < INPUT_LENGTH )) || break
      char=${INPUT:CURSOR:1}
      [[ $char == '"' || $char == \\ ]] || WORD+=\\
    fi
    WORD+=$char
    (( ++CURSOR ))
  done
  (( CURSOR < INPUT_LENGTH )) || rule_error "unterminated double quote" "$start"
  (( ++CURSOR ))
}

# Stops at unquoted whitespace, ';' or any of the stop characters, without consuming it.
read_word() {
  local stop_chars=$1 char
  WORD='' WORD_QUOTED=0
  while (( CURSOR < INPUT_LENGTH )); do
    char=${INPUT:CURSOR:1}
    case $char in
      "'") WORD_QUOTED=1; read_single_quoted ;;
      '"') WORD_QUOTED=1; read_double_quoted ;;
      \\)
        (( CURSOR + 1 < INPUT_LENGTH )) || rule_error "backslash at the end (nothing to escape)" "$CURSOR"
        WORD_QUOTED=1
        WORD+=${INPUT:CURSOR+1:1}
        (( CURSOR += 2 )) ;;
      *)
        [[ $char == [[:space:]] || $char == ';' || $stop_chars == *"$char"* ]] && return 0
        WORD+=$char
        (( ++CURSOR )) ;;
    esac
  done
}

set_input() {
  local text=$1 location=$2 start=$3 visible before_control
  INPUT=$text INPUT_LENGTH=${#text} INPUT_LOCATION=$location CURSOR=$start
  visible=${text//[$'\t\n\r']/ }
  if [[ $visible == *[[:cntrl:]]* ]]; then
    before_control=${visible%%[[:cntrl:]]*}
    rule_error "control character in the rules" "${#before_control}"
  fi
}

skip_whitespace() {
  while [[ ${INPUT:CURSOR:1} == [[:space:]] ]]; do (( ++CURSOR )); done
}

parse_rules() {
  set_input "$1" "$2" "${3:-0}"
  while :; do
    while [[ ${INPUT:CURSOR:1} == [[:space:]\;] ]]; do (( ++CURSOR )); done
    (( CURSOR < INPUT_LENGTH )) || return 0
    parse_rule
  done
}

parse_rule() {
  local start=$CURSOR match
  parse_match ':'
  match=$REPLY
  parse_actions
  RULE_MATCHES+=("$match")
  RULE_ACTIONS+=("$REPLY")
  RULE_SOURCES+=("${INPUT:start:CURSOR-start}")
}

# The match of a rule ends at ':'. A group (empty end) takes up the whole line and may contain spaces.
parse_match() {
  local end=$1 separator
  local -a alternatives=() terms=()
  while :; do
    [[ -n $end ]] || skip_whitespace
    parse_term
    terms+=("$REPLY")
    [[ -n $end ]] || skip_whitespace
    separator=${INPUT:CURSOR:1}
    if [[ $separator != "$end" && $separator != ['&|'] ]]; then
      [[ -n $end ]] || rule_error "expected '&' or '|' between the patterns of a group" "$CURSOR"
      rule_error "expected '&', '|' or ':' after the pattern (a rule is MATCH:ACTION)" "$CURSOR"
    fi
    (( ++CURSOR ))
    [[ $separator == '&' ]] && continue
    join "$ITEM_SEP" "${terms[@]}"
    alternatives+=("$REPLY")
    terms=()
    [[ $separator == "$end" ]] && break
  done
  join "$LIST_SEP" "${alternatives[@]}"
}

parse_term() {
  local negated=0 start field operator pattern_start
  while [[ ${INPUT:CURSOR:1} == '!' ]]; do
    negated=$(( 1 - negated ))
    (( ++CURSOR ))
  done
  start=$CURSOR
  read_word '|&:=~'
  operator=${INPUT:CURSOR:1}

  if [[ $operator != ['=~'] ]]; then
    [[ -n $WORD ]] || (( WORD_QUOTED )) || rule_error "expected a pattern" "$start"
    if (( ! WORD_QUOTED )) && [[ $WORD =~ ^@[A-Za-z0-9_-]+$ ]]; then
      [[ -n ${GROUP_MATCHES[${WORD#@}]+x} ]] \
        || rule_error "unknown group '$WORD' (define it in the config file, above the groups that use it)" "$start"
      join "$PART_SEP" "$negated" group = "${WORD#@}"
      return 0
    fi
    join "$PART_SEP" "$negated" any = "$WORD"
    return 0
  fi

  (( WORD_QUOTED )) && rule_error "a field name can't be quoted" "$start"
  [[ -n $WORD ]] || rule_error "missing field name before '$operator'" "$CURSOR"
  field=${WORD,,}
  [[ $field == @(class|instance|title|url|workspace|floating|cmd|proc|args|cwd|mode) ]] \
    || rule_error "unknown field '$WORD' (class, instance, title, url, workspace, floating, cmd, proc, args, cwd, mode)" "$start"
  (( ++CURSOR ))
  pattern_start=$CURSOR
  read_word '|&:'
  [[ -n $WORD ]] || (( WORD_QUOTED )) \
    || rule_error "empty pattern after '$field$operator' (\"\" matches an empty value)" "$pattern_start"
  if [[ $operator == '~' ]]; then
    # Bash returns 2, not 1, for a regex that doesn't compile.
    [[ '' =~ $WORD ]]
    (( $? == 2 )) && rule_error "invalid regular expression '$WORD'" "$pattern_start"
  fi
  [[ $field$operator$WORD == 'cwd=~'?(/*) ]] && WORD=$HOME${WORD#\~}
  join "$PART_SEP" "$negated" "$field" "$operator" "$WORD"
}

parse_actions() {
  local -a actions=()
  while :; do
    parse_action
    actions+=("$REPLY")
    [[ ${INPUT:CURSOR:1} == ',' ]] || break
    (( ++CURSOR ))
  done
  join "$LIST_SEP" "${actions[@]}"
}

parse_action() {
  local start=$CURSOR value_start kind value
  read_word ',:'
  if [[ ${INPUT:CURSOR:1} == ':' ]]; then
    (( WORD_QUOTED )) && rule_error "an action kind can't be quoted" "$start"
    [[ -n $WORD ]] || rule_error "missing action kind before ':'" "$CURSOR"
    kind=${WORD,,}
    [[ $kind == @(key|type|exec|i3|sleep) ]] \
      || rule_error "unknown action kind '$WORD' (key, type, exec, i3, sleep, none)" "$start"
    (( ++CURSOR ))
    value_start=$CURSOR
    read_word ','
    value=$WORD
    [[ -n $value ]] || rule_error "empty value after '$kind:'" "$value_start"
  else
    [[ -n $WORD ]] || (( WORD_QUOTED )) || rule_error "expected an action" "$start"
    kind=key value=$WORD value_start=$start
    if (( ! WORD_QUOTED )) && [[ ${WORD,,} == @(none|pass) ]]; then kind=none value=''; fi
  fi
  case $kind in
    key)   parse_chord "$value" "$value_start"; value=$REPLY ;;
    sleep) parse_sleep "$value" "$value_start"; value=$REPLY ;;
  esac
  join "$PART_SEP" "$kind" "$value"
}

parse_chord() {
  local chord=$1 column=$2 key modifiers='' name xdotool_prefix=''
  local -a modifier_names=()
  case $chord in
    [-+])
      key=$chord ;;
    *[-+][-+])
      # ctrl-- and ctrl-+: the last character is the key.
      key=${chord: -1} modifiers=${chord:0:${#chord}-2}
      [[ -n $modifiers ]] || rule_error "missing modifier before '${chord: -2:1}' in '$chord'" "$column" ;;
    *[-+])
      rule_error "missing key after '${chord: -1}' in '$chord'" "$column" ;;
    *[-+]*)
      key=${chord##*[-+]} modifiers=${chord%[-+]*}
      [[ -n $modifiers ]] || rule_error "missing modifier before the key in '$chord'" "$column" ;;
    *)
      key=$chord ;;
  esac
  [[ -n $modifiers ]] && split modifier_names - "${modifiers//+/-}"
  for name in "${modifier_names[@]}"; do
    [[ -n $name ]] || rule_error "empty modifier in '$chord'" "$column"
    modifier_keysym "$name" \
      || rule_error "unknown modifier '$name' in '$chord' (ctrl, shift, alt, super, hyper, meta, altgr)" "$column"
    [[ +$xdotool_prefix == *"+$REPLY+"* ]] && rule_error "modifier '$name' given twice in '$chord'" "$column"
    xdotool_prefix+=$REPLY+
  done
  key_keysym "$key" \
    || rule_error "unknown key '$key' in '$chord' (a character, a name like esc/enter/tab, or an X keysym: see xev)" "$column"
  REPLY=$xdotool_prefix$REPLY
}

modifier_keysym() {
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

# Some layouts attach the Hyper modifier only to the right-hand keysym.
hyper_keysym() {
  local modifier_map=''
  REPLY=Hyper_L
  is_installed xmodmap && modifier_map=$(xmodmap -pm 2>/dev/null)
  if [[ $modifier_map != *Hyper_L* && $modifier_map == *Hyper_R* ]]; then REPLY=Hyper_R; fi
}

key_keysym() {
  local key=$1 lowercase=${1,,} codepoint
  if (( ${#key} == 1 )); then
    if [[ $key == [A-Za-z0-9] ]]; then REPLY=$key; return 0; fi
    if [[ -n ${PUNCTUATION_KEYSYMS[$key]+x} ]]; then REPLY=${PUNCTUATION_KEYSYMS[$key]}; return 0; fi
    # A leading quote makes printf give the character's code point.
    printf -v codepoint '%d' "'$key"
    (( codepoint > 127 )) || return 1
    printf -v REPLY 'U%04X' "$codepoint"
    return 0
  fi
  case $lowercase in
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
    shift)                 REPLY=Shift_L ;;
    ctrl|control)          REPLY=Control_L ;;
    alt)                   REPLY=Alt_L ;;
    super|win)             REPLY=Super_L ;;
    f[1-9]|f[12][0-9]|f3[0-5]) REPLY=F${lowercase#f} ;;
    *) find_keysym "$key" ;;
  esac
}

declare -A KEYSYMS=() KEYSYM_BY_LOWERCASE=()

load_keysyms() {
  (( ${#KEYSYMS[@]} )) && return 0
  local headers=/usr/include/X11 name lowercase
  [[ -r $headers/keysymdef.h ]] || return 1
  while read -r name; do
    lowercase=${name,,}
    KEYSYMS[$name]=1
    # Names that differ only by case (a, A) are ambiguous, so they get no lowercase entry.
    if [[ -z ${KEYSYM_BY_LOWERCASE[$lowercase]+x} ]]; then KEYSYM_BY_LOWERCASE[$lowercase]=$name
    else KEYSYM_BY_LOWERCASE[$lowercase]=''
    fi
  done < <(
    sed -n 's/^#define XK_\([A-Za-z0-9_]*\)[[:space:]].*/\1/p' "$headers/keysymdef.h"
    [[ -r $headers/XF86keysym.h ]] \
      && sed -n 's/^#define XF86XK_\([A-Za-z0-9_]*\)[[:space:]].*/XF86\1/p' "$headers/XF86keysym.h"
  )
}

find_keysym() {
  local name=$1
  REPLY=$name
  [[ $name =~ ^0x[0-9A-Fa-f]{1,8}$ || $name =~ ^U[0-9A-Fa-f]{4,6}$ ]] && return 0
  [[ $name =~ ^[A-Za-z0-9_]+$ ]] || return 1
  # Without the X11 headers there is no list to check against: xdotool will judge.
  load_keysyms || return 0
  [[ -n ${KEYSYMS[$name]+x} ]] && return 0
  REPLY=${KEYSYM_BY_LOWERCASE[${name,,}]-}
  [[ -n $REPLY ]]
}

parse_sleep() {
  local value=${1,,} column=$2 number unit whole fraction=''
  [[ $value =~ ^([0-9]+(\.[0-9]+)?|\.[0-9]+)(ms|s)?$ ]] \
    || rule_error "sleep takes a number, optionally with ms or s (sleep:150ms, sleep:0.2)" "$column"
  number=${BASH_REMATCH[1]} unit=${BASH_REMATCH[3]:-s}
  if [[ $unit == ms ]]; then
    [[ $number == +([0-9]) ]] || rule_error "milliseconds must be a whole number (sleep:150ms)" "$column"
    number=$(( 10#$number ))
    (( number <= 10000 )) || rule_error "sleep is limited to 10 s" "$column"
    milliseconds_to_seconds "$number"
    return 0
  fi
  whole=${number%%.*}
  whole=$(( 10#${whole:-0} ))
  [[ $number == *.* ]] && fraction=${number#*.}
  if (( whole > 10 )) || [[ $whole == 10 && $fraction == *[1-9]* ]]; then
    rule_error "sleep is limited to 10 s" "$column"
  fi
  REPLY=$whole${fraction:+.$fraction}
}

# ---- Config file ----

# Groups are defined under their name with the @, bindings under their plain name.
CONFIG_LINES=() BINDING_NAMES=() GROUP_NAMES=()
declare -A DEFINITION_FIRST_LINE=() DEFINITION_LINE_COUNT=()

is_blank_or_comment() { [[ $1 =~ ^[[:space:]]*(#|$) ]]; }

# A config file next to the script keeps a standalone copy self-contained.
find_config() {
  local script beside_script user_config=${XDG_CONFIG_HOME:-${HOME:-}/.config}/i3-context-keys/config
  script=$(readlink -f -- "${BASH_SOURCE[0]}")
  beside_script=${script%/*}/i3-context-keys.conf
  if [[ -e $beside_script ]]; then opt_config=$beside_script
  elif [[ -e $user_config ]]; then opt_config=$user_config
  else die 2 "no config file: create $beside_script or $user_config"
  fi
}

load_config() {
  local index line name=''
  [[ -n $opt_config ]] || find_config
  [[ -f $opt_config && -r $opt_config ]] || die 2 "can't read the config file $opt_config"
  mapfile -t CONFIG_LINES <"$opt_config"
  for index in "${!CONFIG_LINES[@]}"; do
    line=${CONFIG_LINES[index]}
    is_blank_or_comment "$line" && continue
    if [[ $line =~ ^(@?[A-Za-z0-9_-]+)[[:space:]]*= ]]; then
      name=${BASH_REMATCH[1]}
      [[ -z ${DEFINITION_FIRST_LINE[$name]+x} ]] \
        || die 2 "$opt_config:$(( index + 1 )): '$name' is already defined on line $(( DEFINITION_FIRST_LINE[$name] + 1 ))"
      DEFINITION_FIRST_LINE[$name]=$index
      if [[ $name == '@'* ]]; then GROUP_NAMES+=("${name#@}"); else BINDING_NAMES+=("$name"); fi
    elif [[ $line != [[:space:]]* || -z $name ]]; then
      die 2 "$opt_config:$(( index + 1 )): expected NAME = RULES, @GROUP = PATTERNS, or an indented line below one"
    fi
    DEFINITION_LINE_COUNT[$name]=$(( index - DEFINITION_FIRST_LINE[$name] + 1 ))
  done
  for name in "${GROUP_NAMES[@]}"; do parse_group "$name"; done
}

definition_location() {
  local first=${DEFINITION_FIRST_LINE[$1]}
  REPLY=$opt_config:$(( first + 1 ))
}

# Calls PARSER with the text, location and start column of each line of a definition.
parse_definition() {
  local name=$1 parser=$2 first index line start before_value
  first=${DEFINITION_FIRST_LINE[$name]}
  for (( index = first; index < first + DEFINITION_LINE_COUNT[$name]; index++ )); do
    line=${CONFIG_LINES[index]} start=0
    is_blank_or_comment "$line" && continue
    if (( index == first )); then
      before_value=${line%%=*}
      start=$(( ${#before_value} + 1 ))
    fi
    "$parser" "$line" "$opt_config:$(( index + 1 ))" "$start"
  done
}

parse_group() {
  local name=$1
  GROUP_LINES=()
  parse_definition "@$name" parse_group_line
  definition_location "@$name"
  (( ${#GROUP_LINES[@]} )) || die 2 "$REPLY: '@$name' has no patterns"
  join "$LIST_SEP" "${GROUP_LINES[@]}"
  GROUP_MATCHES[$name]=$REPLY
}

parse_group_line() {
  set_input "$1" "$2" "$3"
  skip_whitespace
  (( CURSOR < INPUT_LENGTH )) || return 0
  parse_match ''
  GROUP_LINES+=("$REPLY")
}

parse_binding() {
  local name=$1
  if [[ $name == '@'* || -z ${DEFINITION_FIRST_LINE[$name]+x} ]]; then
    die 2 "no binding '$name' in $opt_config (it has: ${BINDING_NAMES[*]:-none})"
  fi
  RULE_MATCHES=() RULE_ACTIONS=() RULE_SOURCES=()
  parse_definition "$name" parse_rules
  definition_location "$name"
  (( ${#RULE_SOURCES[@]} )) || die 2 "$REPLY: '$name' has no rules"
}

check_config() {
  local name
  load_config
  (( ${#BINDING_NAMES[@]} )) || die 2 "no bindings in $opt_config"
  for name in "${GROUP_NAMES[@]}"; do
    format_match "${GROUP_MATCHES[$name]}"
    printf '@%s = %s\n' "$name" "$REPLY"
  done
  for name in "${BINDING_NAMES[@]}"; do
    parse_binding "$name"
    printf '%s\n' "$name"
    print_rules '  '
    warn_unreachable_rules "$name: "
  done
}

# ---- Dependencies ----

is_installed() { command -v "$1" >/dev/null 2>&1; }

rules_use_i3() {
  join "$LIST_SEP" '' "${RULE_ACTIONS[@]}"
  [[ $REPLY == *"${LIST_SEP}i3$PART_SEP"* ]]
}

require_dependencies() {
  local tool
  local -a required=(xdotool xprop ps) missing=()
  rules_use_i3 && required+=(i3-msg)
  for tool in "${required[@]}"; do
    is_installed "$tool" || missing+=("$tool")
  done
  (( ${#missing[@]} )) && die 3 "not installed: ${missing[*]}"
  [[ -n ${DISPLAY:-} ]] || die 3 "no X display (DISPLAY is not set)"
}

check_dependencies() {
  local tool purpose status exit_code=0
  while read -r tool purpose; do
    status=ok
    if ! is_installed "$tool"; then
      status=missing
      [[ $purpose == required ]] && exit_code=3
    fi
    printf '%-8s %-12s %s\n' "$status" "$tool" "$purpose"
  done <<'EOF'
xdotool required
xprop required
ps required
i3-msg optional: runs i3:COMMAND actions
xmodmap optional: keeps modifiers you hold from mixing with the keys sent
xinput optional: presses modifiers you still hold again afterwards
xset optional: keeps CapsLock from changing the keys sent
flock optional: keeps quick presses from mixing
jq optional: finds the focused tab in kitty and WezTerm
ss optional: tells several zellij sessions apart
notify-send optional: shows errors as notifications
EOF
  return "$exit_code"
}

# ---- Focused window ----

CTX_WINDOW='' CTX_CLASS='' CTX_INSTANCE='' CTX_TITLE='' CTX_PID=''
CTX_DESKTOP='' CTX_WORKSPACE='' CTX_FLOATING=no
CTX_CHAIN=() CTX_CMDS=() CTX_PIDS=() CTX_NOTES=()
CTX_TITLE_LOADED=0 CTX_WORKSPACE_LOADED=0 CTX_PROGRAMS_LOADED=0

load_context() {
  if [[ -n ${CONTEXT_KEYS_FAKE:-} ]]; then load_fake_context; return 0; fi
  local properties
  CTX_WINDOW=${opt_window:-$(xdotool getactivewindow 2>/dev/null)}
  if [[ ! $CTX_WINDOW =~ ^[0-9]+$ ]]; then
    CTX_WINDOW='' CTX_TITLE_LOADED=1 CTX_PROGRAMS_LOADED=1
    CTX_NOTES+=("no focused window")
    return 0
  fi
  properties=$(xprop -id "$CTX_WINDOW" -notype WM_CLASS _NET_WM_PID _NET_WM_DESKTOP I3_FLOATING_WINDOW 2>/dev/null)
  if [[ $properties =~ WM_CLASS\ =\ \"(([^\"\\]|\\.)*)\",\ \"(([^\"\\]|\\.)*)\" ]]; then
    CTX_INSTANCE=${BASH_REMATCH[1]//\\\"/\"}
    CTX_CLASS=${BASH_REMATCH[3]//\\\"/\"}
  fi
  [[ $properties =~ _NET_WM_PID\ =\ ([0-9]+) ]] && CTX_PID=${BASH_REMATCH[1]}
  [[ $properties =~ _NET_WM_DESKTOP\ =\ ([0-9]+) ]] && CTX_DESKTOP=${BASH_REMATCH[1]}
  [[ $properties == *'I3_FLOATING_WINDOW = 1'* ]] && CTX_FLOATING=yes
}

load_workspace() {
  local properties names index=0 desktop=$CTX_DESKTOP
  (( CTX_WORKSPACE_LOADED )) && return 0
  CTX_WORKSPACE_LOADED=1
  # In the C locale xprop escapes every byte that isn't ASCII, whatever the locale of i3 is.
  properties=$(LC_ALL=C xprop -root -notype _NET_CURRENT_DESKTOP _NET_DESKTOP_NAMES 2>/dev/null)
  # 0xFFFFFFFF is a window on all workspaces.
  if [[ -z $desktop || $desktop == 4294967295 ]]; then
    [[ $properties =~ _NET_CURRENT_DESKTOP\ =\ ([0-9]+) ]] || return 0
    desktop=${BASH_REMATCH[1]}
  fi
  names=${properties#*_NET_DESKTOP_NAMES = }
  while [[ $names =~ ^\"(([^\"\\]|\\.)*)\"(,\ )?(.*)$ ]]; do
    names=${BASH_REMATCH[4]}
    if (( index == desktop )); then printf -v CTX_WORKSPACE '%b' "${BASH_REMATCH[1]}"; return 0; fi
    (( ++index ))
  done
}

# Browsers don't tell their address. Extensions can put it into the title, as for password managers.
url_in_title() {
  local url='https?://[^][:space:]"<>|]+'
  load_title
  REPLY=''
  [[ $CTX_TITLE =~ $url ]] && REPLY=${BASH_REMATCH[0]}
}

load_title() {
  (( CTX_TITLE_LOADED )) && return 0
  CTX_TITLE_LOADED=1
  CTX_TITLE=$(xdotool getwindowname "$CTX_WINDOW" 2>/dev/null)
}

# For the tests: a made-up window, optionally with the real processes below CONTEXT_KEYS_FAKE_PID.
load_fake_context() {
  CTX_WINDOW=${CONTEXT_KEYS_FAKE_WINDOW:-1}
  CTX_CLASS=${CONTEXT_KEYS_FAKE_CLASS:-}
  CTX_INSTANCE=${CONTEXT_KEYS_FAKE_INSTANCE:-}
  CTX_TITLE=${CONTEXT_KEYS_FAKE_TITLE:-} CTX_TITLE_LOADED=1
  CTX_PID=${CONTEXT_KEYS_FAKE_PID:-}
  CTX_WORKSPACE=${CONTEXT_KEYS_FAKE_WORKSPACE:-} CTX_WORKSPACE_LOADED=1
  CTX_FLOATING=${CONTEXT_KEYS_FAKE_FLOATING:-no}
  opt_dry_run=1
  [[ -n $CTX_PID ]] && return 0
  read -ra CTX_CHAIN <<<"${CONTEXT_KEYS_FAKE_CHAIN:-}"
  (( ${#CTX_CHAIN[@]} )) && CTX_CMDS=("${CTX_CHAIN[-1]}")
  CTX_PROGRAMS_LOADED=1
}

# ---- Programs in the terminal ----

# The program in front of a terminal leads the foreground process group of its tty. One terminal
# process can own many ttys (windows, tabs, splits), and X only tells which window is focused.
# WINDOWID in the programs' environment and tmux's focus tracking narrow that down. The ttys that
# are left are all candidates, and a rule must match every one of them.

declare -A PROC_NAME=() PROC_TTY=() PROC_GROUP=() PROC_FOREGROUND_GROUP=() PROC_CHILDREN=() GROUP_MEMBERS=()
ALL_PROCESSES_LOADED=0

# One entry per candidate terminal, its programs joined by ITEM_SEP
CANDIDATE_CHAINS=() CANDIDATE_CMDS=() CANDIDATE_PIDS=()

# Reads only the processes below the given one, which is many times faster than ps.
load_processes_below() {
  local index=0 pid children_file
  local -a queue=("$1") children
  (( ALL_PROCESSES_LOADED )) && return 0
  if [[ ! -e /proc/$$/task/$$/children ]]; then load_all_processes; return 0; fi
  while (( index < ${#queue[@]} )); do
    pid=${queue[index]}
    (( ++index ))
    [[ -z ${PROC_NAME[$pid]+x} ]] && read_process "$pid" || continue
    for children_file in "/proc/$pid/task/"*/children; do
      children=()
      { read -ra children <"$children_file"; } 2>/dev/null
      queue+=("${children[@]}")
    done
  done
}

read_process() {
  local pid=$1 stat='' name
  local -a fields
  { read -r -d '' stat <"/proc/$pid/stat"; } 2>/dev/null
  [[ -n $stat ]] || return 1
  # PID (NAME) STATE PARENT GROUP SESSION TTY FOREGROUND_GROUP ..., and NAME can contain anything.
  name=${stat#*\(}
  read -ra fields <<<"${stat##*\) }"
  PROC_NAME[$pid]=${name%\)*}
  PROC_GROUP[$pid]=${fields[2]}
  PROC_FOREGROUND_GROUP[$pid]=${fields[5]}
  PROC_CHILDREN[${fields[1]}]+="$pid "
  GROUP_MEMBERS[${fields[2]}]+="$pid "
  tty_name "${fields[4]}"
  PROC_TTY[$pid]=$REPLY
}

# The device number has its minor part in bits 0-7 and 20-31, and the major part in between.
tty_name() {
  local major=$(( $1 >> 8 & 0xfff )) minor=$(( $1 & 0xff | $1 >> 12 & 0xfff00 ))
  if (( $1 == 0 )); then REPLY='?'
  elif (( major >= 136 && major <= 143 )); then REPLY=pts/$(( (major - 136) * 256 + minor ))
  elif (( major == 4 && minor < 64 )); then REPLY=tty$minor
  else REPLY=$major:$minor
  fi
}

load_all_processes() {
  local pid parent group foreground_group tty name
  ALL_PROCESSES_LOADED=1
  PROC_CHILDREN=() GROUP_MEMBERS=()
  while read -r pid parent group foreground_group tty name; do
    PROC_NAME[$pid]=$name
    PROC_TTY[$pid]=$tty
    PROC_GROUP[$pid]=$group
    PROC_FOREGROUND_GROUP[$pid]=$foreground_group
    PROC_CHILDREN[$parent]+="$pid "
    GROUP_MEMBERS[$group]+="$pid "
  done < <(ps -e -o pid=,ppid=,pgid=,tpgid=,tty=,comm= 2>/dev/null)
}

process_env() {
  local pid=$1 name=$2 entry
  local -a entries=()
  REPLY=''
  { mapfile -d '' -t entries <"/proc/$pid/environ"; } 2>/dev/null || return 1
  for entry in "${entries[@]}"; do
    if [[ $entry == "$name="* ]]; then REPLY=${entry#*=}; return 0; fi
  done
  return 1
}

process_window_id() {
  process_env "$1" WINDOWID || return 1
  if [[ $REPLY =~ ^0[xX][0-9a-fA-F]+$ ]]; then REPLY=$(( 16#${REPLY:2} )); fi
  [[ $REPLY =~ ^[0-9]+$ ]]
}

foreground_process() {
  local group=${PROC_FOREGROUND_GROUP[$1]:--1} member
  local -a members=()
  (( group > 0 )) || return 1
  # Its parent may have exited, so that it is no longer below the terminal.
  [[ -n ${GROUP_MEMBERS[$group]-} ]] || (( ALL_PROCESSES_LOADED )) || load_all_processes
  REPLY=$group
  read -ra members <<<"${GROUP_MEMBERS[$group]:-}"
  # A shell script that runs tmux stays in front of it as the group leader.
  if [[ ${PROC_NAME[$group]-} == @(sh|dash|bash|zsh|ksh|fish) ]]; then
    for member in "${members[@]}"; do
      if [[ ${PROC_NAME[$member]} == 'tmux: client' ]]; then REPLY=$member; return 0; fi
    done
  fi
  [[ -n ${PROC_NAME[$group]+x} ]] && return 0
  # The group leader has exited: any other member will do.
  (( ${#members[@]} )) || return 1
  REPLY=${members[0]}
}

# Sets TTY_ROOTS to the first process on each other tty below the given processes. Doesn't look
# below those ttys, nor into other jobs on own_tty.
find_child_ttys() {
  local own_tty=$1 index=0 pid child tty
  shift
  local -a queue=("$@") children=()
  local -A seen_ttys=()
  TTY_ROOTS=()
  while (( index < ${#queue[@]} )); do
    pid=${queue[index]}
    (( ++index ))
    read -ra children <<<"${PROC_CHILDREN[$pid]:-}"
    for child in "${children[@]}"; do
      tty=${PROC_TTY[$child]:-?}
      if [[ $tty == '?' ]]; then
        queue+=("$child")
      elif [[ $tty == "$own_tty" ]]; then
        if [[ ${PROC_GROUP[$child]} == "${PROC_GROUP[$pid]}" || ${PROC_TTY[$pid]:-?} == '?' ]]; then
          queue+=("$child")
        fi
      elif [[ -z ${seen_ttys[$tty]-} ]]; then
        seen_ttys[$tty]=1
        TTY_ROOTS+=("$child")
      fi
    done
  done
}

add_program() {
  FOUND_CHAIN+=("$1") FOUND_CMDS+=("$1") FOUND_PIDS+=("$2")
}

is_shell() { [[ $1 == @(sh|dash|bash|zsh|ksh|fish) ]]; }

shell_runs_script() {
  local argument
  local -a arguments=()
  read_arguments "$1" || return 1
  for argument in "${arguments[@]:1}"; do
    [[ $argument == -[!-]*c* || $argument == -c || $argument != -* ]] && return 0
  done
  return 1
}

# Sets the caller's array arguments.
read_arguments() {
  arguments=()
  { mapfile -d '' -t arguments <"/proc/$1/cmdline"; } 2>/dev/null
  (( ${#arguments[@]} ))
}

# Programs that the one in front has started and that share the terminal with it, such as the editor
# of git commit. A shell at its prompt has only helpers there.
add_programs_in_group() {
  local leader=$1 member name seen=$ITEM_SEP$2$ITEM_SEP
  local -a members=()
  is_shell "${PROC_NAME[$leader]}" && ! shell_runs_script "$leader" && return 0
  read -ra members <<<"${GROUP_MEMBERS[${PROC_GROUP[$leader]}]}"
  for member in "${members[@]}"; do
    name=${PROC_NAME[$member]}
    [[ $member != "$leader" && ${PROC_TTY[$member]} == "${PROC_TTY[$leader]}" ]] || continue
    is_shell "$name" || [[ $seen == *"$ITEM_SEP$name$ITEM_SEP"* ]] && continue
    seen+=$name$ITEM_SEP
    add_program "$name" "$member"
  done
}

# Appends the program in front of a process's tty to FOUND_CHAIN, FOUND_CMDS and FOUND_PIDS, then
# whatever runs inside it: a tmux or zellij pane, or a terminal of its own (sudo, script, nvim's
# :terminal).
collect_programs() {
  local pid=$1 depth=$2 name=${3:-} leader own_window='' root
  local -a group_members=() roots=()
  if ! foreground_process "$pid"; then
    [[ -n $name ]] && add_program "$name" "$pid"
    return 0
  fi
  leader=$REPLY

  if [[ ${PROC_NAME[$leader]} == @(tmux|'tmux: client') ]]; then
    FOUND_CHAIN+=(tmux)
    if (( depth < 5 )) && query_tmux_client "$leader"; then
      load_processes_below "$TMUX_PANE_PID"
      collect_programs "$TMUX_PANE_PID" $(( depth + 1 )) "$TMUX_PANE_CMD"
    else
      FOUND_CMDS+=(tmux) FOUND_PIDS+=("$leader")
    fi
    return 0
  fi

  if [[ ${PROC_NAME[$leader]} == zellij ]]; then
    FOUND_CHAIN+=(zellij)
    if (( depth < 5 )) && find_zellij_pane "$leader"; then
      collect_programs "$REPLY" $(( depth + 1 ))
    else
      FOUND_CMDS+=(zellij) FOUND_PIDS+=("$leader")
    fi
    return 0
  fi

  name=${name:-${PROC_NAME[$leader]}}
  add_program "$name" "$leader"
  add_programs_in_group "$leader" "$name"
  (( depth < 5 )) || return 0
  process_window_id "$pid" && own_window=$REPLY
  read -ra group_members <<<"${GROUP_MEMBERS[${PROC_GROUP[$leader]}]}"
  find_child_ttys "${PROC_TTY[$leader]}" "${group_members[@]}"
  roots=("${TTY_ROOTS[@]}")
  for root in "${roots[@]}"; do
    # A terminal emulator started from here has a window of its own.
    process_window_id "$root" && [[ -n $own_window && $REPLY != "$own_window" ]] && continue
    collect_programs "$root" $(( depth + 1 ))
  done
}

keep_ttys_of_window() {
  local root
  local -a kept=()
  if (( ${#TTY_ROOTS[@]} < 2 )) || [[ -z $CTX_WINDOW ]]; then return 0; fi
  for root in "${TTY_ROOTS[@]}"; do
    process_window_id "$root" && (( REPLY == CTX_WINDOW )) && kept+=("$root")
  done
  (( ${#kept[@]} )) && TTY_ROOTS=("${kept[@]}")
}

# kitty and WezTerm know which of their tabs and splits is the active one.
keep_tty_active_in_terminal() {
  local root address pane='' variable=''
  (( ${#TTY_ROOTS[@]} > 1 )) && is_installed jq || return 0
  root=${TTY_ROOTS[0]}
  if process_env "$root" KITTY_LISTEN_ON; then
    address=$REPLY
    pane=$(timeout 1 kitten @ --to "$address" ls 2>/dev/null | jq -r --argjson window "${CTX_WINDOW:-0}" '
      .[] | select(.platform_window_id == $window)
      | .tabs[] | select(.is_active) | .windows[] | select(.is_active) | .id' 2>/dev/null)
    variable=KITTY_WINDOW_ID
  elif process_env "$root" WEZTERM_UNIX_SOCKET; then
    address=$REPLY
    # The focused pane it reports is in the right tab, but can be an earlier split of it.
    pane=$({
      WEZTERM_UNIX_SOCKET=$address timeout 1 wezterm cli list-clients --format json
      WEZTERM_UNIX_SOCKET=$address timeout 1 wezterm cli list --format json
    } 2>/dev/null | jq -rs --argjson pid "$CTX_PID" '
      . as [$clients, $panes]
      | ($clients[] | select(.pid == $pid) | .focused_pane_id) as $focused
      | ($panes[] | select(.pane_id == $focused) | .tab_id) as $tab
      | $panes[] | select(.tab_id == $tab and .is_active) | .pane_id' 2>/dev/null)
    variable=WEZTERM_PANE
  fi
  [[ $pane =~ ^[0-9]+$ ]] || return 0
  for root in "${TTY_ROOTS[@]}"; do
    if process_env "$root" "$variable" && [[ $REPLY == "$pane" ]]; then TTY_ROOTS=("$root"); return 0; fi
  done
}

keep_ttys_focused_in_tmux() {
  local root
  local -a focused=() possible=()
  (( ${#TTY_ROOTS[@]} > 1 )) || return 0
  for root in "${TTY_ROOTS[@]}"; do
    TMUX_FOCUS=unknown
    foreground_process "$root" && [[ ${PROC_NAME[$REPLY]} == tmux* ]] && query_tmux_client "$REPLY"
    [[ $TMUX_FOCUS == yes ]] && focused+=("$root")
    [[ $TMUX_FOCUS != no ]] && possible+=("$root")
  done
  if (( ${#focused[@]} == 1 )); then TTY_ROOTS=("${focused[@]}")
  elif (( ${#possible[@]} )); then TTY_ROOTS=("${possible[@]}")
  fi
}

# Runs only when a rule needs it, because it is the slowest step.
load_programs() {
  local root
  local -a roots=()
  (( CTX_PROGRAMS_LOADED )) && return 0
  CTX_PROGRAMS_LOADED=1
  [[ $CTX_PID =~ ^[1-9][0-9]*$ ]] || return 0
  load_processes_below "$CTX_PID"
  [[ -n ${PROC_NAME[$CTX_PID]+x} ]] || return 0

  find_child_ttys "${PROC_TTY[$CTX_PID]}" "$CTX_PID"
  keep_ttys_of_window
  keep_tty_active_in_terminal
  keep_ttys_focused_in_tmux
  roots=("${TTY_ROOTS[@]}")
  for root in "${roots[@]}"; do
    FOUND_CHAIN=() FOUND_CMDS=() FOUND_PIDS=()
    collect_programs "$root" 0
    (( ${#FOUND_CHAIN[@]} )) || continue
    join "$ITEM_SEP" "${FOUND_CHAIN[@]}"
    CANDIDATE_CHAINS+=("$REPLY")
    join "$ITEM_SEP" "${FOUND_CMDS[@]}"
    CANDIDATE_CMDS+=("$REPLY")
    CANDIDATE_PIDS+=("${FOUND_PIDS[*]}")
  done
  if (( ${#CANDIDATE_CHAINS[@]} > 1 )); then
    CTX_NOTES+=("${#CANDIDATE_CHAINS[@]} terminals could be the focused one (tabs of one window): a rule must match all of them")
  fi
  use_candidate 0
}

use_candidate() {
  [[ -n ${CANDIDATE_CHAINS[$1]+x} ]] || return 0
  split CTX_CHAIN "$ITEM_SEP" "${CANDIDATE_CHAINS[$1]}"
  split CTX_CMDS "$ITEM_SEP" "${CANDIDATE_CMDS[$1]}"
  read -ra CTX_PIDS <<<"${CANDIDATE_PIDS[$1]}"
}

# Empty when the candidates disagree.
innermost_program() {
  local cmds
  REPLY=''
  (( ${#CTX_CMDS[@]} )) && REPLY=${CTX_CMDS[-1]}
  for cmds in "${CANDIDATE_CMDS[@]}"; do
    if [[ ${cmds##*"$ITEM_SEP"} != "$REPLY" ]]; then REPLY=''; return 0; fi
  done
}

# Asks the tmux server of a client process for its active pane, and whether its terminal has the
# focus: TMUX_PANE_PID, TMUX_PANE_CMD and TMUX_FOCUS (yes, no or unknown).
query_tmux_client() {
  local pid=$1 index tty tmpdir='' format
  local client_tty pane_pid pane_cmd focus_events client_flags terminal_features
  local -a arguments=() socket_option=()
  TMUX_PANE_PID='' TMUX_PANE_CMD='' TMUX_FOCUS=unknown
  is_installed tmux || return 1
  tty=/dev/${PROC_TTY[$pid]}

  read_arguments "$pid" || return 1
  for (( index = 1; index < ${#arguments[@]}; index++ )); do
    case ${arguments[index]} in
      -L|-S)
        socket_option=("${arguments[index]}" "${arguments[index+1]:-}")
        (( ++index )) ;;
      -L?*|-S?*) socket_option=("${arguments[index]:0:2}" "${arguments[index]:2}") ;;
      -c|-f|-T) (( ++index )) ;;
      -*) ;;
      *) break ;;
    esac
  done
  if (( ! ${#socket_option[@]} )) && process_env "$pid" TMUX && [[ -n $REPLY ]]; then
    socket_option=(-S "${REPLY%%,*}")
  fi
  process_env "$pid" TMUX_TMPDIR && tmpdir=$REPLY

  # read merges consecutive tabs, so '=' and ',' keep fields that can be empty from vanishing.
  format=$'#{client_tty}\t#{pane_pid}\t=#{pane_current_command}\t=#{focus-events}\t=#{client_flags}\t,#{client_termfeatures},'
  while IFS=$'\t' read -r client_tty pane_pid pane_cmd focus_events client_flags terminal_features; do
    [[ $client_tty == "$tty" ]] || continue
    TMUX_PANE_PID=$pane_pid TMUX_PANE_CMD=${pane_cmd#=}
    if [[ $focus_events == =@(1|on) && $terminal_features == *,focus,* ]]; then
      TMUX_FOCUS=no
      [[ ,${client_flags#=}, == *,focused,* ]] && TMUX_FOCUS=yes
    fi
    return 0
  done < <(
    unset TMUX
    [[ -n $tmpdir ]] && export TMUX_TMPDIR=$tmpdir
    tmux "${socket_option[@]}" list-clients -F "$format" 2>/dev/null
  )
  return 1
}

# Sets REPLY to the first process in the focused pane of a zellij client.
find_zellij_pane() {
  local client=$1 server session='' line pane='' process
  local -a servers=() panes=() processes=()
  is_installed zellij || return 1
  find_zellij_servers "$client"
  (( ${#servers[@]} == 1 )) || return 1
  server=${servers[0]}
  load_processes_below "$server"
  read -ra processes <<<"${PROC_CHILDREN[$server]-}"
  for process in "${processes[@]}"; do
    process_env "$process" ZELLIJ_SESSION_NAME && session=$REPLY && break
  done
  [[ -n $session ]] || return 1

  # CLIENT_ID PANE COMMAND, below a heading
  while read -r _ line _; do
    [[ $line == @(terminal|plugin)_+([0-9]) && " ${panes[*]} " != *" $line "* ]] && panes+=("$line")
  done < <(timeout 1 zellij --session "$session" action list-clients 2>/dev/null)
  # Several clients can look at different panes, and nothing tells which client is which.
  (( ${#panes[@]} == 1 )) && [[ ${panes[0]} == terminal_* ]] || return 1
  pane=${panes[0]#terminal_}
  for process in "${processes[@]}"; do
    if process_env "$process" ZELLIJ_PANE_ID && [[ $REPLY == "$pane" ]]; then REPLY=$process; return 0; fi
  done
  return 1
}

# Sets the caller's array servers to the server that a client is connected to, or else to all of them.
find_zellij_servers() {
  local client=$1 sockets='' line peer process
  servers=()
  is_installed ss && sockets=$(ss -xpH 2>/dev/null)
  while read -r line; do
    [[ $line == *"pid=$client,"* && $line =~ \*\ +([0-9]+)\ +users: ]] || continue
    peer=${BASH_REMATCH[1]}
    if [[ $sockets =~ [[:space:]]$peer\ +\*\ [^$'\n']*\"zellij\",pid=([0-9]+), && ${BASH_REMATCH[1]} != "$client" ]]; then
      servers=("${BASH_REMATCH[1]}")
      return 0
    fi
  done <<<"$sockets"
  while read -r process; do
    [[ -n $process ]] && servers+=("$process")
  done < <(ps -u "$UID" -o pid=,args= 2>/dev/null | awk '$2 ~ /(^|\/)zellij$/ && $3 == "--server" { print $1 }')
}

command_lines() {
  local pid
  local -a arguments
  REPLIES=()
  for pid in "${CTX_PIDS[@]}"; do
    read_arguments "$pid" && REPLIES+=("${arguments[*]}")
  done
}

working_directory() {
  REPLY=''
  (( ${#CTX_PIDS[@]} )) && REPLY=$(readlink "/proc/${CTX_PIDS[-1]}/cwd" 2>/dev/null)
}

declare -A NVIM_MODE_NAMES=([n]=normal [i]=insert [v]=visual [V]=visual [$'\x16']=visual [s]=select [S]=select
  [$'\x13']=select [R]=replace [c]=command [t]=terminal [r]=prompt)
declare -A NVIM_MODES=()

nvim_mode() {
  local pid
  REPLY=''
  for pid in "${CTX_PIDS[@]}"; do
    [[ ${PROC_NAME[$pid]-} == nvim ]] || continue
    [[ -n ${NVIM_MODES[$pid]+x} ]] || query_nvim_mode "$pid"
    REPLY=${NVIM_MODES[$pid]}
    return 0
  done
}

# Neovim listens on a socket named after its process. The one on the terminal may only be the
# interface, with the editor in a child process.
query_nvim_mode() {
  local pid=$1 server socket directory mode
  local -a children=()
  NVIM_MODES[$pid]=''
  is_installed nvim || return 0
  directory=${XDG_RUNTIME_DIR:-}
  process_env "$pid" XDG_RUNTIME_DIR && directory=$REPLY
  read -ra children <<<"${PROC_CHILDREN[$pid]-}"
  for server in "$pid" "${children[@]}"; do
    for socket in "$directory/nvim.$server".* "${TMPDIR:-/tmp}/nvim."*/*/"nvim.$server".*; do
      [[ -S $socket ]] || continue
      # Neovim doesn't answer while it waits for the rest of a command.
      mode=$(timeout 0.3 nvim --server "$socket" --remote-expr 'mode()' 2>/dev/null) || continue
      NVIM_MODES[$pid]=${NVIM_MODE_NAMES[${mode:0:1}]-}
      return 0
    done
  done
}

# ---- Matching ----

find_matching_rule() {
  local index
  MATCHED_RULE=-1
  shopt -s nocasematch
  for index in "${!RULE_MATCHES[@]}"; do
    if rule_matches "$index"; then MATCHED_RULE=$index; break; fi
  done
  shopt -u nocasematch
  (( MATCHED_RULE >= 0 ))
}

rule_matches() {
  local rule=$1 candidate=0
  use_candidate 0
  while match_holds "${RULE_MATCHES[rule]}"; do
    # Only now: the first check may have loaded the candidates.
    (( ++candidate < ${#CANDIDATE_CHAINS[@]} )) || return 0
    use_candidate "$candidate"
  done
  return 1
}

match_holds() {
  local alternative
  local -a alternatives
  split alternatives "$LIST_SEP" "$1"
  for alternative in "${alternatives[@]}"; do
    all_terms_match "$alternative" && return 0
  done
  return 1
}

all_terms_match() {
  local term matched
  local -a terms parts
  split terms "$ITEM_SEP" "$1"
  for term in "${terms[@]}"; do
    split parts "$PART_SEP" "$term"
    matched=1
    field_matches "${parts[@]:1}" || matched=0
    (( matched != parts[0] )) || return 1
  done
}

field_matches() {
  local field=$1 operator=$2 pattern=$3
  case $field in
    group)    match_holds "${GROUP_MATCHES[$pattern]}" ;;
    class)    any_value_matches "$operator" "$pattern" "$CTX_CLASS" ;;
    instance) any_value_matches "$operator" "$pattern" "$CTX_INSTANCE" ;;
    title)    load_title; any_value_matches "$operator" "$pattern" "$CTX_TITLE" ;;
    url)      url_in_title; any_value_matches "$operator" "$pattern" "$REPLY" ;;
    workspace) load_workspace; any_value_matches "$operator" "$pattern" "$CTX_WORKSPACE" ;;
    floating) any_value_matches "$operator" "$pattern" "$CTX_FLOATING" ;;
    args)     load_programs; command_lines; any_value_matches "$operator" "$pattern" "${REPLIES[@]}" ;;
    cwd)      load_programs; working_directory; any_value_matches "$operator" "$pattern" "$REPLY" ;;
    mode)     load_programs; nvim_mode; any_value_matches "$operator" "$pattern" "$REPLY" ;;
    cmd)      load_programs; any_value_matches "$operator" "$pattern" "${CTX_CMDS[@]}" ;;
    proc)     load_programs; any_value_matches "$operator" "$pattern" "${CTX_CHAIN[@]}" ;;
    any)
      [[ $pattern == '*' ]] && return 0
      any_value_matches "$operator" "$pattern" "$CTX_CLASS" "$CTX_INSTANCE" && return 0
      load_programs
      any_value_matches "$operator" "$pattern" "${CTX_CHAIN[@]}" ;;
  esac
}

any_value_matches() {
  local operator=$1 pattern=$2 value
  shift 2
  for value in "$@"; do
    if [[ $operator == '~' && $value =~ $pattern ]]; then return 0; fi
    # shellcheck disable=SC2053
    if [[ $operator == '=' && $value == $pattern ]]; then return 0; fi
  done
  return 1
}

# ---- Output ----

quote_value() {
  if [[ $1 =~ ^[A-Za-z0-9_.*?+/%^-][A-Za-z0-9_.*?@+/%^-]*$ ]]; then REPLY=$1; else REPLY="'${1//\'/\'\\\'\'}'"; fi
}

format_term() {
  local negated field operator text
  local -a parts
  split parts "$PART_SEP" "$1"
  negated=${parts[0]} field=${parts[1]} operator=${parts[2]}
  quote_value "${parts[3]}"
  case $field in
    any)   text=$REPLY ;;
    group) text=@$REPLY ;;
    *)     text=$field$operator$REPLY ;;
  esac
  (( negated )) && text=!$text
  REPLY=$text
}

format_match() {
  local alternative term text='' alternative_text
  local -a alternatives terms
  split alternatives "$LIST_SEP" "$1"
  for alternative in "${alternatives[@]}"; do
    alternative_text=''
    split terms "$ITEM_SEP" "$alternative"
    for term in "${terms[@]}"; do
      format_term "$term"
      alternative_text+=${alternative_text:+ & }$REPLY
    done
    text+=${text:+ | }$alternative_text
  done
  REPLY=$text
}

format_actions() {
  local action kind text=''
  local -a actions parts
  split actions "$LIST_SEP" "${RULE_ACTIONS[$1]}"
  for action in "${actions[@]}"; do
    split parts "$PART_SEP" "$action"
    kind=${parts[0]}
    case $kind in
      none)      REPLY=none ;;
      key|sleep) REPLY=$kind:${parts[1]} ;;
      *)         quote_value "${parts[1]}"; REPLY=$kind:$REPLY ;;
    esac
    text+=${text:+, }$REPLY
  done
  REPLY=$text
}

format_matched_rule() {
  format_actions "$MATCHED_RULE"
  REPLY="rule $(( MATCHED_RULE + 1 )) (${RULE_SOURCES[MATCHED_RULE]}) => $REPLY"
}

print_rules() {
  local indent=${1:-} index match
  for index in "${!RULE_MATCHES[@]}"; do
    format_match "${RULE_MATCHES[index]}"
    match=$REPLY
    format_actions "$index"
    printf '%srule %d: %s => %s\n' "$indent" "$(( index + 1 ))" "$match" "$REPLY"
  done
}

warn_unreachable_rules() {
  local prefix=${1:-} index match_all
  join "$PART_SEP" 0 any = '*'
  match_all=$REPLY
  for (( index = 0; index < ${#RULE_MATCHES[@]} - 1; index++ )); do
    if [[ $LIST_SEP${RULE_MATCHES[index]}$LIST_SEP == *"$LIST_SEP$match_all$LIST_SEP"* ]]; then
      warn "${prefix}rule $(( index + 1 )) matches every window: the rules after it never run"
      return 0
    fi
  done
}

# Rules for the focused window, most specific first. A shell prompt is no reason for a rule of its own.
suggest_rules() {
  local program window_name=${CTX_INSTANCE:-$CTX_CLASS} rules=''
  innermost_program
  program=$REPLY
  if [[ -n $program && $program != "$window_name" && $program != @(sh|bash|dash|zsh|fish|ksh) ]]; then
    quote_value "$program"
    rules=$REPLY:KEY
  fi
  if [[ -n $window_name ]]; then
    quote_value "$window_name"
    rules+=${rules:+  }$REPLY:KEY
  fi
  REPLY=$rules
}

print_context() {
  local window=none chains='' cmds='' candidate=0 note
  load_title
  load_programs
  [[ -n $CTX_WINDOW ]] && printf -v window '0x%x (%d)' "$CTX_WINDOW" "$CTX_WINDOW"
  while :; do
    use_candidate "$candidate"
    printf -v REPLY '%s > ' "${CTX_CHAIN[@]}"
    chains+=${chains:+ | }${REPLY% > }
    cmds+=${cmds:+ | }${CTX_CMDS[*]-}
    (( ++candidate < ${#CANDIDATE_CHAINS[@]} )) || break
  done
  printf 'window:    %s\n' "$window"
  printf 'class:     %s\n' "$CTX_CLASS"
  printf 'instance:  %s\n' "$CTX_INSTANCE"
  printf 'title:     %s\n' "$CTX_TITLE"
  printf 'pid:       %s\n' "${CTX_PID:--}"
  printf 'proc:      %s\n' "${chains:--}"
  printf 'cmd:       %s\n' "${cmds:--}"
  use_candidate 0
  command_lines
  for REPLY in "${REPLIES[@]}"; do printf 'args:      %s\n' "$REPLY"; done
  working_directory
  [[ -n $REPLY ]] && printf 'cwd:       %s\n' "$REPLY"
  nvim_mode
  [[ -n $REPLY ]] && printf 'mode:      %s\n' "$REPLY"
  url_in_title
  [[ -n $REPLY ]] && printf 'url:       %s\n' "$REPLY"
  load_workspace
  printf 'workspace: %s\n' "$CTX_WORKSPACE"
  printf 'floating:  %s\n' "$CTX_FLOATING"
  for note in "${CTX_NOTES[@]}"; do printf 'note:      %s\n' "$note"; done
}

# ---- Actions ----

LOCK_FD=''

# A quick second press waits for the first one's keys.
take_lock() {
  is_installed flock || return 0
  if ! exec {LOCK_FD}>"${XDG_RUNTIME_DIR:-/tmp}/i3-context-keys.$UID.lock" || ! flock -w 2 "$LOCK_FD"; then
    warn "could not take the lock, going on"
  fi
}

release_lock() {
  [[ -n $LOCK_FD ]] || return 0
  exec {LOCK_FD}>&-
  LOCK_FD=''
}

# Modifiers that are still held would mix with the keys sent. xdotool's --clearmodifiers presses them
# again even if they were let go in the meantime, which leaves them stuck, and it loses CapsLock. So
# all modifiers are released here, and afterwards only those are pressed that a keyboard reports as
# down: releasing a key through xdotool doesn't change the state of the keyboard it is held on.

KEYBOARD_CLEARED=0 CAPS_LOCK_WAS_ON=0
MODIFIER_KEYCODES=() KEYBOARD_IDS=() HELD_KEYCODES=()

find_modifier_keycodes() {
  local line
  while read -r line; do
    while [[ $line =~ ([A-Za-z0-9_]+)\ +\(0x([0-9a-f]+)\)(.*) ]]; do
      line=${BASH_REMATCH[3]}
      [[ ${BASH_REMATCH[1]} == *_Lock ]] || MODIFIER_KEYCODES+=($(( 16#${BASH_REMATCH[2]} )))
    done
  done < <(xmodmap -pm 2>/dev/null)
}

find_keyboards() {
  local line
  while read -r line; do
    # The XTEST keyboard is xdotool's own. A mouse holds modifiers only for the key its button sends,
    # and if it fails to report their release, pressing them again would leave them stuck.
    [[ $line == *XTEST* || ${line,,} == *mouse* ]] && continue
    [[ $line =~ id=([0-9]+)[[:space:]]+\[slave\ +keyboard ]] && KEYBOARD_IDS+=("${BASH_REMATCH[1]}")
  done < <(xinput list --short 2>/dev/null)
}

find_held_modifiers() {
  local id keycode pressed=''
  HELD_KEYCODES=()
  for id in "${KEYBOARD_IDS[@]}"; do pressed+=$(xinput query-state "$id" 2>/dev/null); done
  for keycode in "${MODIFIER_KEYCODES[@]}"; do
    [[ $pressed == *"key[$keycode]=down"* ]] && HELD_KEYCODES+=("$keycode")
  done
}

clear_keyboard() {
  (( KEYBOARD_CLEARED )) && return 0
  KEYBOARD_CLEARED=1
  is_installed xmodmap && find_modifier_keycodes
  if is_installed xset && [[ $(xset q 2>/dev/null) =~ Caps\ Lock:\ +on ]]; then
    CAPS_LOCK_WAS_ON=1
    xdotool key --delay 0 Caps_Lock
  fi
}

restore_keyboard() {
  local keycode
  local -a pressed_again
  (( KEYBOARD_CLEARED )) || return 0
  KEYBOARD_CLEARED=0
  (( CAPS_LOCK_WAS_ON )) && xdotool key --delay 0 Caps_Lock
  CAPS_LOCK_WAS_ON=0

  is_installed xinput || return 0
  find_keyboards
  find_held_modifiers
  (( ${#HELD_KEYCODES[@]} )) || return 0
  pressed_again=("${HELD_KEYCODES[@]}")
  send_keycodes keydown "${pressed_again[@]}"
  # One that was let go just before this keydown would now be stuck.
  find_held_modifiers
  for keycode in "${pressed_again[@]}"; do
    [[ " ${HELD_KEYCODES[*]} " == *" $keycode "* ]] || send_keycodes keyup "$keycode"
  done
}

# One command per key in a single xdotool call: it can crash on a long list joined by '+'.
send_keycodes() {
  local direction=$1 keycode
  local -a commands=()
  shift
  for keycode in "$@"; do commands+=("$direction" --delay 0 "$keycode"); done
  xdotool "${commands[@]}"
}

run_xdotool() {
  local command=$1 keycode
  local -a release_modifiers=()
  shift
  if (( ! opt_keep_modifiers )); then
    clear_keyboard
    for keycode in "${MODIFIER_KEYCODES[@]}"; do release_modifiers+=(keyup --delay 0 "$keycode"); done
  fi
  xdotool "${release_modifiers[@]}" "$command" --delay "$opt_key_delay" -- "$@"
}

send_keys() {
  (( $# )) || return 0
  run_xdotool key "$@" || { FAILED_ACTION="xdotool key $*"; return 1; }
}

# A subshell, so that the command doesn't inherit the lock: a program it leaves in the background
# would hold it for as long as it runs.
run_command() (
  release_lock
  load_title
  export CONTEXT_KEYS_WINDOW=$CTX_WINDOW CONTEXT_KEYS_CLASS=$CTX_CLASS CONTEXT_KEYS_INSTANCE=$CTX_INSTANCE
  export CONTEXT_KEYS_TITLE=$CTX_TITLE CONTEXT_KEYS_CMD=$2
  load_programs
  working_directory
  export CONTEXT_KEYS_CWD=$REPLY
  exec bash -c "$1" </dev/null
)

run_actions() {
  local index kind value program
  local -a actions parts pending_keys=()
  innermost_program
  program=$REPLY
  split actions "$LIST_SEP" "${RULE_ACTIONS[$1]}"
  for index in "${!actions[@]}"; do
    split parts "$PART_SEP" "${actions[index]}"
    kind=${parts[0]} value=${parts[1]}
    if [[ $kind == key ]]; then pending_keys+=("$value"); continue; fi
    send_keys "${pending_keys[@]}" || return 1
    pending_keys=()
    case $kind in
      type)
        run_xdotool type "$value" || { FAILED_ACTION="xdotool type"; return 1; } ;;
      exec)
        # Nothing follows, so a long-running command needn't block the next press.
        if (( index == ${#actions[@]} - 1 )); then restore_keyboard; release_lock; fi
        run_command "$value" "$program" || { FAILED_ACTION="exec: $value"; return 1; } ;;
      i3)
        i3-msg -q -- "$value" >/dev/null || { FAILED_ACTION="i3: $value"; return 1; } ;;
      sleep)
        sleep "$value" ;;
    esac
  done
  send_keys "${pending_keys[@]}"
}

# ---- Command line ----

require_milliseconds() {
  [[ $2 =~ ^[0-9]+$ ]] || die 2 "$1 takes a whole number of milliseconds, not '$2'"
}

parse_options() {
  local index
  local -a flags
  while (( $# )); do
    case $1 in
      --window=*|--delay=*|--key-delay=*|--wait=*|--bind=*|--config=*)
        set -- "${1%%=*}" "${1#*=}" "${@:2}"
        continue ;;
      -[a-zA-Z][a-zA-Z]*)
        flags=()
        for (( index = 1; index < ${#1}; index++ )); do flags+=("-${1:index:1}"); done
        set -- "${flags[@]}" "${@:2}"
        continue ;;
      -w|--window|-d|--delay|--key-delay|--wait|-b|--bind|--config)
        (( $# > 1 )) || die 2 "$1 needs a value"
        parse_value_option "$1" "$2"
        shift ;;
      -n|--dry-run)  opt_dry_run=1 ;;
      -c|--check)    opt_check=1 ;;
      -x|--context)  opt_context=1 ;;
      -v|--verbose)  opt_verbose=1 ;;
      --keep-modifiers) opt_keep_modifiers=1 ;;
      --notify)      opt_notify=on ;;
      --no-notify)   opt_notify=off ;;
      --check-deps)  check_dependencies; exit ;;
      -h|--help)     usage; exit 0 ;;
      -V|--version)  printf '%s %s\n' "$PROG" "$VERSION"; exit 0 ;;
      --)            RULE_ARGS+=("${@:2}"); break ;;
      -?*)           die 2 "unknown option '$1' (see --help)" ;;
      *)             RULE_ARGS+=("$1") ;;
    esac
    shift
  done
}

parse_value_option() {
  local option=$1 value=$2
  case $option in
    -w|--window)
      if [[ $value =~ ^0[xX][0-9a-fA-F]+$ ]]; then value=$(( 16#${value:2} )); fi
      [[ $value =~ ^[0-9]+$ ]] || die 2 "--window takes a decimal or 0x hex window id, not '$value'"
      opt_window=$value ;;
    --wait)
      [[ $value =~ ^[0-9]+(\.[0-9]+)?$ ]] || die 2 "--wait takes a number of seconds, not '$value'"
      opt_wait=$value ;;
    -d|--delay)
      require_milliseconds "$option" "$value"
      opt_delay=$value ;;
    --key-delay)
      require_milliseconds "$option" "$value"
      opt_key_delay=$value ;;
    -b|--bind)
      [[ -n $value ]] || die 2 "$option needs a name"
      opt_bind=$value ;;
    --config)
      opt_config=$value ;;
  esac
}

load_rules() {
  local index rule_count
  if [[ -n $opt_bind ]]; then
    (( ${#RULE_ARGS[@]} )) && die 2 "--bind can't be combined with RULES"
    load_config
    parse_binding "$opt_bind"
    return 0
  fi
  for index in "${!RULE_ARGS[@]}"; do
    rule_count=${#RULE_SOURCES[@]}
    parse_rules "${RULE_ARGS[index]}" "argument $(( index + 1 ))"
    (( ${#RULE_SOURCES[@]} > rule_count )) || rule_error "no rules in this argument (a rule is MATCH:ACTION)" 0
  done
}

show_context() {
  print_context
  if (( ! ${#RULE_SOURCES[@]} )); then
    suggest_rules
    [[ -n $REPLY ]] && printf 'try:       %s\n' "$REPLY"
    return 0
  fi
  if ! find_matching_rule; then printf 'match:     none\n'; return 1; fi
  format_matched_rule
  printf 'match:     %s\n' "$REPLY"
}

report_no_match() {
  local program
  innermost_program
  program=$REPLY
  log "no rule matches class='$CTX_CLASS' instance='$CTX_INSTANCE' cmd='${CTX_CMDS[*]-}'"
  (( opt_dry_run )) && printf 'match: none\n'
  [[ $opt_notify == on ]] && notify "$PROG" "no rule for ${CTX_CLASS:-this window}${program:+ / $program}"
}

main() {
  parse_options "$@"
  if (( ! ${#RULE_ARGS[@]} )) && [[ -z $opt_bind ]]; then
    if (( opt_check )); then check_config; exit 0; fi
    if (( ! opt_context )); then
      printf 'usage: %s [OPTIONS] RULES... | --bind NAME   (--help for more)\n' "$PROG" >&2
      exit 2
    fi
  fi
  load_rules
  if (( opt_check )); then print_rules; warn_unreachable_rules; exit 0; fi

  [[ -n ${CONTEXT_KEYS_FAKE:-} ]] || require_dependencies
  [[ $opt_wait == 0 ]] || sleep "$opt_wait"
  load_context
  if (( opt_context )); then show_context; exit; fi
  if ! find_matching_rule; then report_no_match; exit 1; fi

  format_matched_rule
  log "$REPLY  [class='$CTX_CLASS' cmd='${CTX_CMDS[*]-}']"
  if (( opt_dry_run )); then printf 'match: %s\n' "$REPLY"; exit 0; fi

  take_lock
  if (( opt_delay )); then
    milliseconds_to_seconds "$opt_delay"
    sleep "$REPLY"
  fi
  FAILED_ACTION=''
  run_actions "$MATCHED_RULE"
  restore_keyboard
  [[ -z $FAILED_ACTION ]] || die 4 "action failed: $FAILED_ACTION"
}

main "$@"
