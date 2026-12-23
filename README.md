# i3-context-keys

One i3 keybind that does different things depending on the focused window, or on the program running in its terminal. It sees through tmux and zellij too.

This is just a shell script. Run it as a standalone file, or install it as a regular command.

## Requirements

- X11 (no Wayland)
- Bash 4.4+
- `xdotool`, `xprop`, `ps`

Made for i3 and only tested there. It should also work with other X11 window managers, using their own keybinds or a hotkey daemon like `sxhkd`. Only `i3:` actions need i3.

### Optional

| Tool | Used for |
|---|---|
| `xmodmap`, `xinput`, `xset` | keeping held modifiers and CapsLock out of the keys sent |
| `flock` | keeping quick presses from mixing |
| `jq` | finding the active tab in kitty and WezTerm |
| `ss` | telling several zellij sessions apart |
| `notify-send` | error popups |

Once you have the script, `i3-context-keys --check-deps` shows what is missing.

### Packages

#### Arch

```sh
sudo pacman -S --needed xdotool xorg-xprop procps-ng xorg-xmodmap xorg-xinput xorg-xset
```

#### Debian, Ubuntu

```sh
sudo apt install xdotool x11-utils procps x11-xserver-utils xinput
```

## Installation

### Standalone

Download the script and make it executable:

```sh
curl -LO https://raw.githubusercontent.com/kargayerde/i3-context-keys/master/i3-context-keys.sh
chmod +x i3-context-keys.sh
```

Use its full path wherever the examples below say `i3-context-keys`.

### Arch package

```sh
mkdir i3-context-keys && cd i3-context-keys
curl -LO https://github.com/kargayerde/i3-context-keys/releases/latest/download/PKGBUILD
makepkg -si
```

This needs `base-devel`. It installs the required packages too, and pacman lists the optional ones. The example config goes in `/usr/share/doc/i3-context-keys/`. Remove it all with `sudo pacman -R i3-context-keys`.

### As a command, from source

```sh
git clone https://github.com/kargayerde/i3-context-keys.git
cd i3-context-keys
sudo make install
```

This also installs the man page, and puts a copy of `example.conf` in `/usr/local/share/doc/i3-context-keys/`. It doesn't touch your own config. `sudo make uninstall` removes all of it.

To install without root, use `make install PREFIX="$HOME/.local"`. If i3 can't find the command, use its full path.

## Usage

### 1. Write the rules

Put them in `~/.config/i3-context-keys/config`, or in `i3-context-keys.conf` next to the script:

```
copy = nvim:y  ghostty|urxvt:ctrl-shift-c  *:ctrl-c

paste =
  nvim:p
  ghostty|urxvt:ctrl-shift-v
  *:ctrl-v
```

The first rule that matches wins. Check the file with `i3-context-keys --check`.

See [example.conf](example.conf) for more to copy: tabs, save, find, media keys, closing windows.

### 2. Bind the keys in i3

```
set $context-bind exec --no-startup-id i3-context-keys --bind
bindsym --release F9  $context-bind copy
bindsym --release F10 $context-bind paste
```

Keep `--release`, or the keys sent get lost. Reload i3 after changing its config. Changes to the rules apply right away.

### Without a config file

```
bindsym --release F9 exec --no-startup-id "i3-context-keys 'nvim:y *:ctrl-c'"
```

### Example: a back key

Goes back in a browser, seeks back in mpv, and undoes everywhere else:

```
@browser = firefox|chromium
@terminal = ghostty|urxvt

back =
  @browser:alt-Left
  mpv:Left
  vim|nvim:Escape,u
  nano:alt-u
  @terminal:none
  *:ctrl-z
```

Names with `@` are groups you can reuse in any rule. `@terminal:none` is there because `Ctrl+Z` would suspend other terminal programs.

## Rules

A rule is `MATCH:ACTION`.

### Matches

| Match | Meaning |
|---|---|
| `nvim` | window class, window instance or terminal program |
| `class=` `instance=` `title=` | that window property only |
| `workspace=` | name of the workspace |
| `floating=yes` | floating window (i3 only) |
| `url=` | address in the browser, [needs an extension](#browser-address) |
| `cmd=` | program running in the terminal |
| `proc=` | same, but also matches tmux and zellij themselves |
| `args=` | its whole command line |
| `cwd=` | the folder it runs in |
| `mode=` | Neovim's mode: `normal`, `insert`, `visual`, `select`, `replace`, `command`, `terminal` |
| `@browser` | a group |
| `*` | anything |

- Combine with `&` (and), `|` (or), `!` (not).
- `=` takes a glob, `~` a regex: `title~"pull request"`.
- Upper and lower case don't matter.

For example, paste properly in Neovim's insert mode, and do nothing on production servers:

```
paste =
  nvim&mode=insert:ctrl-r,+
  ssh&args~prod:none
  nvim:p
  *:ctrl-v
```

### Actions

| Action | Meaning |
|---|---|
| `ctrl-shift-v` | send keys |
| `type:"text"` | type text |
| `exec:"command"` | run a shell command |
| `i3:"command"` | run an i3 command |
| `sleep:150ms` | wait |
| `none` | do nothing |

Chain them with commas: `nvim:Escape,type:":w",Return`

### Terminals

tmux and zellij work out of the box. In kitty and WezTerm the script can also tell which tab or split is active, if `jq` is installed. For kitty, turn on remote control in `kitty.conf`:

```
allow_remote_control socket-only
listen_on unix:@kitty
```

### Browser address

Browsers don't tell other programs which page is open. Install an extension that adds the address to the window title, such as [URL in title](https://chromewebstore.google.com/detail/url-in-title/ignpacbgnbnkaiooknalneoeladjnfgb) for Chrome or [Add URL to Window Title](https://addons.mozilla.org/firefox/addon/add-url-to-window-title) for Firefox. Then use `url~github.com`. Quote full addresses: `url="https://github.com/*"`.

### Finding names

Run this and focus a window within 3 seconds:

```sh
i3-context-keys --context --wait 3
```

It prints the window's names, the program in it, and rules to start from.
See `i3-context-keys --help` for all options and `man i3-context-keys` for the full reference.

## Limitations

- A rule can't send the key it is bound to.
- Over SSH it only sees `ssh`.
- If one window has several terminal tabs or splits, it may not know which one is focused. Then only rules that match all of them apply. kitty and WezTerm can be [asked](#terminals), and in other terminals running tmux 3.2+ with `focus-events on` in them helps.
- Modifiers pressed while text is being typed mix with it.

## Tests

```sh
make test
```

The key tests need `Xvfb`, a C compiler and the libXi and libXtst headers. The app tests use whichever of Neovim, git, zellij, kitty and WezTerm you have. The rest is skipped.

## License

[GPL-3.0-or-later](LICENSE)
