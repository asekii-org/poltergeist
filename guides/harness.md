---
title: Harness
description: Run a GUI app per test case, drive it, and compare its screenshots with golden PNGs.
tags: [testing, screenshots, golden-images]
---

# Harness

`require "poltergeist/harness"` (not loaded by `require "poltergeist"`)
runs a GUI app per test case, drives it, screenshots its window and
compares the shots with golden PNGs.

| Mode (`-m`)     | App runs in                                | Screenshots      |
|-----------------|--------------------------------------------|------------------|
| `kde` (default) | your KDE Plasma session                    | KWin ScreenShot2 |
| `sway`          | a nested sway, headless or windowed (`-S`) | screencopy       |

`kde` **takes over your keyboard and pointer**; a real Escape press
aborts (exit 130). It needs the [input devices](installation.md#input-devices)
set up. Use `sway` for CI. Shots are opaque (translucency
composited over black) and show no pointer.

In `kde` the window loses its server-side decoration, so shots hold its
client area. When another program's window takes the focus, the harness
takes it back before the next key or shot and prints a note; the app's
own other window taking it fails the case.

## Subject

The harness is your own executable. The app must use the given app id as
its Wayland app id.

```crystal
require "poltergeist/harness"

class MyApp < Poltergeist::Harness::Subject
  def name : String
    "myapp"
  end

  def arguments(test : Poltergeist::Harness::Case, app_id : String) : Array(String)
    ["--class", app_id]
  end
end

exit Poltergeist::Harness.run(ARGV, MyApp.new)
```

Optional overrides: `binary`, `keys` (extra case keys) with `check`,
`env`, `cleanup`.

Terminal emulators subclass `Poltergeist::Harness::Terminal`. Its shell
is `/bin/sh` with `PS1='$ '`, no `ENV`, `LC_ALL=C.UTF-8` and history in
the case's output directory, so output matches on every machine.

```crystal
class MyTerm < Poltergeist::Harness::Terminal
  def name : String
    "myterm"
  end

  def arguments(options : Options, app_id : String) : Array(String)
    ["--size", "#{options.cols}x#{options.rows}", "--class", app_id,
     "-e", "sh", "-c", options.command]
  end
end
```

## Command line

```
HARNESS [-m MODE] [-S] [-b BINARY] [-c FILE] [-o DIR] [-u] [-x] [-v] [CASE...]
HARNESS setup
```

| Flag | Meaning                                   |
|------|-------------------------------------------|
| `-b` | app executable (default `Subject#binary`) |
| `-c` | cases file (default `cases.yml`)          |
| `-o` | output directory (default `out`)          |
| `-u` | write goldens                             |
| `-x` | stop at the first failure                 |
| `-v` | verbose                                   |

Runs the named cases, or all, in file order. Exit 0 all passed, 1 a case
failed, 2 usage or cases-file error. `setup` lets the executable take
screenshots in `kde` mode; run it once per executable path.

`out/<case>/` holds the app's log, `fifo.log` (every FIFO line), the
shots and `<shot>.diff.png` on mismatch. A failed `expect` names the last
line it skipped.

The app gets `POLTERGEIST_FIFO` (`echo LINE > "$POLTERGEIST_FIFO"`,
awaited by step `expect LINE`), `POLTERGEIST_DIR` (the case's output
directory) and, in `sway` mode, `SWAYSOCK`.

## Cases file

`cases.yml` maps case names (letters, digits, `_`, `.`, `-`) to keys;
`#` starts a comment.
Quote strings holding `: ` or ` #`; single quotes keep backslashes.
Coordinates are logical pixels in the client area. Goldens sit next to
the cases file: `goldens/<mode>/<case>/<shot>.png`, else the shared
`goldens/<case>/<shot>.png`; `-u` writes the mode's own.

```yaml
# Selects a word with a double click, copies it and checks the clipboard.
selection:
  size: 30x5
  run: |-
    printf 'alpha bravo charlie\n'; echo shown > "$POLTERGEIST_FIFO"; exec sleep infinity
  steps:
    - expect shown
    - copy nothing
    - move 5 8
    - click left 2
    - key ctrl+shift+c
    - clipboard alpha
```

| Key                        | Meaning                  | Default    |
|----------------------------|--------------------------|------------|
| `at: X Y`                  | client area position     | `100 100`  |
| `timeout: SECONDS`         | limit for the whole case | `30`       |
| `modes: [MODE, …]`         | runs only in these modes | every mode |
| `layout: LAYOUT [VARIANT]` | xkb layout, `sway` only  | `us`       |
| `steps: [STEP, …]`         | steps, in order          |            |

`Terminal` adds:

| Key               | Meaning                                       | Default                 |
|-------------------|-----------------------------------------------|-------------------------|
| `size: COLSxROWS` | terminal size                                 | `80x24`                 |
| `font: NAME`      | font; a path with `/` is relative to the file | `Terminal#default_font` |
| `run: COMMAND`    | shell command (`sh -c`)                       | `exec sleep infinity`   |

On another `layout`, `key` and `type` name what that layout types: on
`fr`, `key ctrl+q` presses the key in the place of A.

### Steps

Input:

| Step                               | Meaning                                        |
|------------------------------------|------------------------------------------------|
| `type TEXT`                        | types TEXT                                     |
| `key COMBO...`                     | presses combinations: `ctrl+shift+c`, `Return` |
| `press KEY` / `release KEY`        | holds or releases a key                        |
| `move X Y`                         | moves the pointer                              |
| `click [BUTTON] [COUNT] [on TEXT]` | `left`, `middle`, `right`; default `left 1`    |
| `point TEXT`                       | moves the pointer to what TEXT describes       |
| `down [BUTTON]` / `up [BUTTON]`    | presses or releases a button                   |
| `drag X1 Y1 X2 Y2 [BUTTON]`        | drags between the points                       |
| `scroll DY [DX]`                   | wheel notches; positive is down, right         |
| `swipe DY [DX]`                    | two-finger touchpad flick in pixels            |
| `preedit TEXT`, `commit TEXT`      | input method preedit or commit (`sway` only)   |
| `copy TEXT`                        | puts TEXT on the clipboard                     |
| `resize WIDTH HEIGHT`              | resizes the client area                        |
| `close`                            | closes the window; the app must exit           |

Checks and waits:

| Step                                                    | Meaning                                                   |
|---------------------------------------------------------|-----------------------------------------------------------|
| `expect TEXT`                                           | waits for line TEXT on the FIFO                           |
| `sleep MS`                                              | waits                                                     |
| `settle`                                                | waits until the window stops changing                     |
| `blinks [MS]`                                           | changes and returns to an earlier look within MS (2000)   |
| `steady [MS]`                                           | no change for MS (1500)                                   |
| `changes [MS]`                                          | changes within MS (1000)                                  |
| `shoot NAME [tolerance=N] [pixels=N] [mask=X,Y,W,H]...` | compares a shot with the golden                           |
| `clipboard TEXT`                                        | clipboard equals TEXT within 3 s                          |
| `title TEXT`                                            | title equals TEXT within 3 s                              |
| `window normal\|maximized\|fullscreen\|minimized`       | window state within 3 s (sway floats: normal, fullscreen) |
| `attention`                                             | window asks for attention within 3 s                      |
| `reserved EDGE`                                         | docks reserve more of EDGE than at start; `none`: no more |
| `exit [CODE]`                                           | the app exits, optionally with CODE                       |
| `see TEXT`                                              | the window looks as TEXT says                             |

Focus:

| Step         | Meaning                                                                         |
|--------------|---------------------------------------------------------------------------------|
| `unfocus`    | no app window has focus until the next key step (sway shows an empty workspace) |
| `free-focus` | key steps stop refocusing the window (keys reach e.g. a dock) until `focus`     |
| `focus`      | focuses the window; key steps refocus it again                                  |

Text arguments decode `\n`, `\r`, `\t`, `\e`, `\s`, `\\`, `\xHH`,
`\u{H...}`.

Selecting text with `drag` goes by character cells and may overshoot;
select words with `move` + `click left 2`.

## Judged steps

`see`, `point` and `click … on` ask a model about a screenshot of the
settled window, for screens that vary between runs or targets without
fixed coordinates. Each is one paid API call.

```crystal
require "poltergeist/harness/jev"   # reads TYPESAFE_API_KEY

exit Poltergeist::Harness.run(ARGV, MyApp.new)
```

```yaml
save:
  steps:
    - click on the File menu
    - click on the Save item
    - see a dialog asks for a file name
```

Optional `TYPESAFE_DEFAULT_MODEL` (default `jev-latest`) and
`TYPESAFE_BASE_URL`. A step passes at probability 0.7; change it with
`Poltergeist::Harness.judge = Poltergeist::Harness::Jev.new(0.8)`
(also takes `api_key:`, `model:`, `base_url:`).
Describe a single target ("the Save button in the toolbar").
