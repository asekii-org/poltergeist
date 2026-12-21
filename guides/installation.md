# Installation

Linux only. Pick the parts you need:

| Part                  | Needs                                                                                |
|-----------------------|--------------------------------------------------------------------------------------|
| Shard, nested session | Crystal 1.22+, `wayland-client` and `xkbcommon` headers, `sway`                      |
| Live session          | write access to `/dev/uinput`                                                        |
| Harness, `kde` mode   | KDE Plasma 6 on Wayland, read access to `/dev/input/event*`, `kbuildsycoca6`         |
| MCP server            | a release archive or a source build; `sway` and `dbus-daemon` for nested sessions    |

## System packages

```sh
sudo dnf install wayland-devel libxkbcommon-devel sway          # Fedora
sudo apt install libwayland-dev libxkbcommon-dev sway           # Debian, Ubuntu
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

Live sessions write `/dev/uinput`; the harness's `kde` mode reads
`/dev/input/event*`. Both need the `input` group:

```sh
echo 'KERNEL=="uinput", MODE="0660", GROUP="input"' | sudo tee /etc/udev/rules.d/99-uinput.rules
sudo udevadm control --reload && sudo udevadm trigger /dev/uinput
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
