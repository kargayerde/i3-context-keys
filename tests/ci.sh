#!/usr/bin/env bash
# Installs everything the tests need in a fresh container, then runs them. A skipped test is a failure,
# except for programs that Debian doesn't have, or only in an old version.
#
# Usage:  docker run --rm -e LANG=C.UTF-8 -v "$PWD:/src:ro" -w /src debian:stable bash tests/ci.sh debian
#         docker run --rm -e LANG=C.UTF-8 -v "$PWD:/src:ro" -w /src archlinux bash tests/ci.sh arch

set -euo pipefail

case ${1:-} in
  arch)
    pacman -Syu --noconfirm --needed make gcc i3-wm xorg-server-xvfb xorg-xev xdotool xorg-xprop \
      procps-ng xorg-xmodmap xorg-xinput xorg-xset tmux libxi libxtst \
      neovim git less zellij kitty wezterm mesa jq iproute2
    allowed_skips=none ;;
  debian)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends make gcc libc6-dev i3-wm xvfb x11-utils xdotool \
      x11-xserver-utils xinput tmux procps libx11-dev libxi-dev libxtst-dev \
      neovim git less
    allowed_skips='needs (tmux 3.2|Neovim 0.9|zellij|kitty|wezterm)' ;;
  *)
    echo "usage: bash tests/ci.sh arch|debian" >&2
    exit 2 ;;
esac

bash --version | head -1
make test 2>&1 | tee /tmp/tests.log
if grep -E '^ *skip ' /tmp/tests.log | grep -vE "$allowed_skips"; then
  echo "some tests were skipped" >&2
  exit 1
fi
