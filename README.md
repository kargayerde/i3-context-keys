# i3-context-keys

One i3 keybind, a different action depending on what is focused.

The same key can yank in Neovim, send `Ctrl+Shift+C` in a terminal and `Ctrl+C` everywhere else. Rules can match the window **and the program running inside the terminal**, even through tmux. It is a single Bash script with no daemon and no root access.

## Get it

Requires X11, Bash 4.4+, `xdotool`, `xprop` and `ps`. Optional: `tmux` (to see programs inside it), `notify-send` (error popups), `flock` (keeps quick presses from mixing), `xmodmap`, `xinput` and `xset` (keep modifiers you hold and CapsLock from mixing with the keys sent).

```sh
# Arch
sudo pacman -S --needed xdotool xorg-xprop procps-ng xorg-xmodmap xorg-xinput xorg-xset

# Debian, Ubuntu
sudo apt install xdotool x11-utils procps x11-xserver-utils xinput
```

If something required is missing, the script says what. `--context` also lists missing optional tools.

**As a standalone script:** `i3-context-keys.sh` is all you need. Put it anywhere and make it executable. Its config can sit in the same folder, as `i3-context-keys.conf`:

```sh
chmod +x i3-context-keys.sh
```

**Installed**, as the command `i3-context-keys` with a man page, from a copy of this repository:

```sh
sudo make install
```

Or without root, to `~/.local`: `make install PREFIX="$HOME/.local"`. `make uninstall` with the same `PREFIX` removes it.

The examples below use the installed command. For the standalone script, write its path instead, such as `~/bin/i3-context-keys.sh`. Do the same if i3 can't find the command, because `~/.local/bin` is often missing from its `PATH`.

## Use

Name your bindings in `~/.config/i3-context-keys/config`, or in `i3-context-keys.conf` next to the script (used first if it exists):

```
copy = nvim:y  ghostty|urxvt:ctrl-shift-c  *:ctrl-c

paste =
  nvim:p
  ghostty|urxvt:ctrl-shift-v
  *:ctrl-v

# tmux window, else Ctrl+Tab
next-tab = proc=tmux:ctrl-b,n  *:ctrl-Tab

save = nvim:Escape,type:":w",Return  *:ctrl-s
```

Then bind keys to them in your i3 config:

```
set $context-bind exec --no-startup-id i3-context-keys --bind
bindsym --release F9  $context-bind copy
bindsym --release F10 $context-bind paste
bindsym --release F11 $context-bind next-tab
bindsym --release F12 $context-bind save
```

Changes to the config file apply at the next key press. `i3-context-keys --check` validates it.

For a one-off, put the rules in the i3 config instead:

```
bindsym --release F9 exec --no-startup-id "i3-context-keys 'proc=tmux:ctrl-b,n *:ctrl-Tab'"
```

The double quotes keep i3 from cutting the command off at a `,` or `;`.

### Example: one key to go back / undo

Back in a browser, seek back in mpv, undo in an editor and everywhere else:

```
@browser = firefox|chromium|vivaldi-stable
@terminal = ghostty|urxvt

back =
  @browser:alt-Left
  mpv:Left
  vim|nvim:Escape,u
  nano:alt-u
  @terminal:none
  *:ctrl-z
```

```
bindsym --release F8 $context-bind back
```

`@browser` and `@terminal` are groups: names for a list of apps, shared by all bindings in the config file.

The order matters: `@terminal:none` comes after the editors, so it only applies to other programs in a terminal, where `Ctrl+Z` would suspend them.

## Rules

A rule is `MATCH:ACTION`. Rules are tried left to right and the first match wins.

| Match | Meaning |
|---|---|
| `nvim` | window class, instance or terminal program is exactly this |
| `class=` `instance=` `title=` | window property |
| `cmd=` | program in the terminal's foreground |
| `proc=` | same, but also sees tmux itself |
| `@browser` | group from the config file |
| `*` | any window |

`=` takes a glob and `~` a regex (`title~"pull request"`). Combine with `&` (and), `|` (or) and `!` (not). Matching ignores case.

| Action | Meaning |
|---|---|
| `ctrl-shift-v` | send keys |
| `type:"text"` | type text |
| `exec:"command"` | run a shell command |
| `i3:"command"` | run an i3 command |
| `sleep:150ms` | wait |
| `none` | do nothing |

Chain actions with `,`: `nvim:Escape,type:":w",Return`

## Find names and test rules

Run this, then focus the window you want to inspect:

```console
$ i3-context-keys --context --wait 3
class:     com.mitchellh.ghostty
instance:  ghostty
proc:      tmux > nvim
cmd:       nvim
try:       nvim:KEY  ghostty:KEY
```

(Shortened.) Replace `KEY` in the `try` line with the keys to send. `--dry-run` shows which rule matches without doing anything.

`--help` lists the options. The full reference is in the man page: `man i3-context-keys`, or `man ./i3-context-keys.1` without installing.

## Limitations

- X11 only: no Sway or other Wayland compositors.
- Modifiers you hold are released while keys are sent, and pressed again afterwards if you still hold them (`--keep-modifiers` turns this off). One that you press while text is being typed still mixes with it.
- Bind with `--release`. Otherwise i3 still has the keyboard while the key is down, and the keys sent get lost.
- A rule can't send the same key it is bound to: i3 would catch it again.
- Over SSH it sees `ssh`, not the remote program.
- With several tabs or splits in one terminal window, the focused one is only known if it runs tmux 3.2+ with `focus-events on`. Otherwise a rule applies only if it matches all of them. Separate windows are told apart if the terminal sets `WINDOWID` (Ghostty does). Titles are never used to guess.

## Tests

```sh
make test
```

The key tests run i3 on a private X server and are skipped without `Xvfb`, a C compiler and the libXi and libXtst headers.

## License

[GPL-3.0-or-later](LICENSE)
