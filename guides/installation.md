---
title: Installation
description: Install the parts you need and set up the input devices.
tags: [installation, uinput]
---

# Installation

Linux only. Pick the parts you need:

| Part                  | Needs                                                                                                           |
|-----------------------|-----------------------------------------------------------------------------------------------------------------|
| Shard, nested session | [Crystal](https://crystal-lang.org/install/) 1.22.3+, `xkbcommon` headers, the `wayland-client` library, `sway` |
| Live session          | [input devices](#input-devices)                                                                                 |
| Harness, `kde` mode   | KDE Plasma 6 on Wayland, [input devices](#input-devices), `kbuildsycoca6`                                       |
| MCP server, nested    | `sway`, `dbus-daemon`                                                                                           |
| MCP server, live      | KDE Plasma 6 on Wayland, [input devices](#input-devices), `poltergeist-mcp setup`                               |

The repository is private: `shards install` and `gh release download`
need GitHub access (`gh auth login`, then `gh auth setup-git`).

## System packages

```sh
sudo dnf install libwayland-client libxkbcommon-devel sway          # Fedora
sudo apt install libwayland-client0 libxkbcommon-dev sway           # Debian, Ubuntu
sudo pacman -S wayland libxkbcommon sway                        # Arch
```

## Shard

```yaml
development_dependencies:
  poltergeist:
    github: asekii-org/poltergeist
```

Run `shards install`, then `require "poltergeist"`.

## Input devices

Live sessions write `/dev/uinput`; the harness's `kde` mode also reads
`/dev/input/event*`. Give the `input` group both and load `uinput` at
boot:

```sh
echo 'KERNEL=="uinput", SUBSYSTEM=="misc", MODE="0660", GROUP="input", OPTIONS+="static_node=uinput"' \
  | sudo tee /etc/udev/rules.d/99-uinput.rules
echo uinput | sudo tee /etc/modules-load.d/uinput.conf
sudo modprobe uinput && sudo udevadm control --reload && sudo udevadm trigger
sudo usermod -aG input "$USER"   # log out and back in
```

Members of `input` can read every keyboard on the machine.

## MCP server

From a release (a static binary):

```sh
gh release download -R asekii-org/poltergeist -p 'poltergeist-*.run'
sh poltergeist-*.run --prefix ~/.local   # default prefix /usr/local
```

`--verify` checks the archive, `--list` shows its files. The `tar.gz`
holds the same tree (`bin/`, `share/`) to unpack under a prefix yourself.

From source: `make build` writes `./poltergeist-mcp`.

Then:

```sh
poltergeist-mcp check   # what works on this machine
poltergeist-mcp setup   # once per executable path, for live screenshots on KDE
```

For Claude Code and Pi, install the [plugin](../plugin/README.md)
instead; it builds or finds the server itself.
