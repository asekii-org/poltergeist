# poltergeist

Drives keyboards, pointers, the clipboard, drag-and-drop and input methods
for testing Wayland programs. Poltergeist starts a headless
[sway](https://swaywm.org) session with a virtual keyboard and pointer;
the program under test opens its windows there and receives input as if a
person were typing and clicking, and the session can take screenshots.
A live session drives the running desktop instead, through kernel input
devices: keyboard, mouse, touchscreen and pen. On top of both, an opt-in
harness runs GUI apps through a cases file and compares their windows
with golden screenshots.

Linux only. Needs the system libraries `wayland-client` and `xkbcommon`,
`sway` on the `PATH` for nested sessions, and write access to
`/dev/uinput` (usually the `input` group) for live sessions.

## Installation

```yaml
development_dependencies:
  poltergeist:
    github: asekii-org/poltergeist
```

## Usage

```crystal
require "poltergeist"

Poltergeist::Nested.open(1280, 800) do |session|
  session.export # windows opened from here on appear in the session

  window = MyApp::Window.new
  session.pointer.move_to(100, 50)
  session.pointer.click
  session.keyboard.type("hello\n")
  session.keyboard.tap(:s, :control)
end
```

Each method returns once the compositor has handled the input; the program
still has to read its events before it sees them.

### Sessions

`Poltergeist::Nested.new(output_width, output_height, layout:, variant:,
sway:, timeout:, cursor:)` starts sway on one headless output and returns
the session; `close` stops it. `Nested.open` does both around a block.
`Nested.available?` tells whether sway is installed. `cursor: false`
draws the pointer invisible, so screenshots never show it: headless sway
paints it into the output.

- `display`, `env`: the `WAYLAND_DISPLAY` name, and the environment a
  child process needs (`WAYLAND_DISPLAY`, `SWAYSOCK`).
- `export`: sets that environment in the current process.
- `width`, `height`: the output in logical pixels; `output_width`,
  `output_height` in buffer pixels.
- `scale = 2.0`: changes the output scale.
- `command("floating enable")`: runs a sway command.
- `layout("fr")`, `layout("de", "nodeadkeys")`: switches the keyboard to
  another xkb layout; windows get the new keymap.

The window that last opened has keyboard focus.

### Keyboard

| Method                                     | Effect                                                |
|--------------------------------------------|-------------------------------------------------------|
| `press(key)`, `release(key)`, `held?(key)` | one key                                               |
| `tap(key, mods = None)`                    | press and release, holding *mods* around it           |
| `hold(mods) { }`                           | hold modifiers while the block runs                   |
| `type(text)`                               | type text with the session's layout (no AltGr levels) |
| `release_all`                              | release everything still down                         |

Keys are `Poltergeist::Key` values named after their position on a US
keyboard (`:a`, `:digit1`, `:enter`, `:left_shift`, `:f12`, `:keypad_add`);
modifiers are `Poltergeist::Mods` (`Shift`, `Control`, `Alt`, `Super`).

### Pointer

| Method                                              | Effect                                                 |
|-----------------------------------------------------|--------------------------------------------------------|
| `move_to(x, y)`                                     | absolute position in logical pixels                    |
| `move_by(dx, dy)`                                   | relative motion, as a mouse sends                      |
| `press(button)`, `release(button)`, `held?(button)` | one button                                             |
| `click(button = Left, count = 1)`                   | clicks in a row (double click: `count: 2`)             |
| `wheel(dy:, dx:)`                                   | wheel notches, positive is down and right              |
| `scroll(dy:, dx:)`, `scroll_end`                    | touchpad scrolling in pixels, then lifting the fingers |
| `release_all`                                       | release every button                                   |

Buttons are `Poltergeist::Button`: `Left`, `Right`, `Middle`, `Back`,
`Forward`.

### Clipboard

`session.clipboard` and `session.primary_selection` (pasted with the
middle button) are `Poltergeist::Clipboard`s:

| Method                        | Effect                                               |
|-------------------------------|------------------------------------------------------|
| `text = "..."`                | offers text under the usual text MIME types          |
| `set({"image/png" => bytes})` | offers bytes under MIME types of your choice         |
| `clear`                       | empties it                                           |
| `mimes`, `read(mime)`, `text` | what it holds; nil when nothing or after the timeout |

While the program under test holds the clipboard, it must take its events
for the read to finish; pass a block that does, and the read runs it while
it waits:

```crystal
window.clipboard = "copied"
session.clipboard.text { window.wait_events(10.milliseconds) } # => "copied"
```

### Drag and drop

`session.drag(x, y, text:, paths:, data:, actions:)` presses the left
button at (*x*, *y*) and starts dragging the data, the way a file manager
does; *paths* become `text/uri-list`.

```crystal
drag = session.drag(10, 10, paths: ["/tmp/report.pdf"])
drag.move_to(200, 150)
drag.drop                                      # or drag.cancel
drag.wait { window.wait_events(10.milliseconds) }
drag.finished? # => true when the program took the drop
drag.action    # => Poltergeist::Drag::Actions::Copy
```

`target` is the MIME type the window under the drag accepts, `dropped?`
whether the drop landed on a window that accepted it, `cancelled?` whether
it ended without a drop.

### Input method

`session.input_method` composes text into the focused text field as an
IME does:

| Method                                                     | Effect                                    |
|------------------------------------------------------------|-------------------------------------------|
| `active?`                                                  | whether a text field takes input          |
| `surrounding_text`, `cursor`, `anchor`, `purpose`, `hints` | what the field reports                    |
| `preedit(text, cursor_begin, cursor_end)`                  | shows text being composed; `""` clears it |
| `commit(text)`                                             | inserts text                              |
| `delete_surrounding(before:, after:)`                      | deletes bytes around the cursor           |

### Screenshots

`session.screenshot` returns a `Poltergeist::Screenshot` of the output in
buffer pixels: `width`, `height`, `pixels` (RGBA, top row first),
`[x, y]` for one pixel as `{r, g, b, a}`, `save(path)` and `to_png(io)`.

### Live sessions

`Poltergeist::Live.new(display, layout:, variant:, stop:, settle:, pace:, grab_wait:)`
connects to the running desktop (`WAYLAND_DISPLAY` by default) and makes
kernel input devices through `/dev/uinput`. Input reaches whatever has
focus, exactly as from real hardware, on any compositor.

```crystal
Poltergeist::Live.open do |session|
  session.pointer.move_to(400, 300)
  session.pointer.click
  session.keyboard.type("hello")
  session.touch.tap(200, 200)
  session.tablet.stroke([{100, 100}, {200, 150}, {300, 100}], 0.7)
end
```

- Pressing the *stop* key (`Escape` by default; nil for none) on a real
  keyboard removes every device at once; later input raises
  `Poltergeist::Stopped`.
- `keyboard` types with the compositor's keymap unless `layout:` names
  another.
- `pointer` covers the whole workspace: `move_to` takes workspace
  coordinates, `move_by` moves relatively, `wheel` turns the wheel;
  `scroll` and `scroll_end` use a touchpad of their own, two fingers
  moving about a pixel a unit (libinput may accelerate it).
- `touch`: `down(x, y, finger)`, `move`, `up`, `down?`, `tap`,
  `swipe(points)`, ten fingers.
- `tablet`: `hover(x, y, tilt_x:, tilt_y:)`, `draw(x, y, pressure)`,
  `stroke(points, pressure)`, `lift`, `leave`, `press`/`release` of
  `StylusButton::Primary` or `Secondary`, `near?`, `touching?`.
- `touch.area=` and `tablet.area=` set the rectangle `{x, y, width,
  height}` the compositor maps them onto when that is one screen of
  several; both cover the workspace until set.
- `screens` (`Screen` with `name`, `x`, `y`, `width`, `height`), `x`, `y`,
  `width`, `height` of the workspace; `clipboard` and
  `primary_selection` as above, when the compositor offers data control.
- New devices wait `settle` (500 ms) for the compositor to open them;
  every report waits `pace` (4 ms).
- When another program grabs a device (EVIOCGRAB), such as an input
  sharing tool, its first report prints a note to stderr: the input goes
  where that program sends it, maybe to another machine.
- Such a tool grabs a new keyboard a moment after it appears, and keys
  sent meanwhile may go astray. `grab_wait` (zero by default) makes a new
  keyboard wait up to that long for the grab, ending early once it
  happens. sshbridge leaves these devices alone from the version with
  `input.ignore` on, also while your own input is on another machine.
- The stop key also works on keyboards that appear during the session. While
  an input sharing tool sends your keyboard to another machine, it does not
  reach this one: bring your input back first.
- A move, the wheel or a press right after a button release waits out
  libinput's debounce window (40 ms), which holds the release back but
  not motion or the wheel.
- `grabbed` names the session's devices that another program holds grabbed
  now.
- `close` releases keys, buttons, fingers and the pen and removes the
  devices.

## Harness

`require "poltergeist/harness"` adds a live-testing harness for GUI apps.
It starts the app per test case, drives it with keyboard and pointer
input, screenshots its window and compares the shots with golden PNGs.
`Poltergeist::Harness::Terminal` covers terminal emulators.

| Mode (`-m`)     | Where the app runs                         | Screenshots      |
|-----------------|--------------------------------------------|------------------|
| `kde` (default) | your KDE Plasma session                    | KWin ScreenShot2 |
| `sway`          | a nested sway, headless or windowed (`-S`) | screencopy       |

`kde` mode **takes over your keyboard and pointer**; press Escape on a
real keyboard to abort. Each mode has its own goldens, falling back to
the shared ones: shots are opaque, with a translucent window composited
over black, and show no pointer.
`kde` needs KDE Plasma 6 on Wayland, read access to `/dev/input/event*`
and `kbuildsycoca6`.

In `kde` mode the window has no server-side decoration, so shots hold
its client area whole. When another program's window takes the focus,
the harness activates the app's window again before the next key or shot
and prints a note; a window of the app itself taking the focus fails the
case.

### Subjects

The harness is an executable of your own: describe the app with a
`Poltergeist::Harness::Subject` and hand it to
`Poltergeist::Harness.run`. The app must take the given app id as its
window class (Wayland app id).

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

A `Subject` may also declare extra case keys (`#keys`, validated in
`#check`), add environment (`#env`) and clean up after the app
(`#cleanup`).

For a terminal emulator subclass `Poltergeist::Harness::Terminal`: cases
take `size`, `font` and `run`, and the shell is `/bin/sh` with `PS1='$ '`,
no `ENV`, its history in the case's output directory and the locale
`C.UTF-8` (`LC_ALL`), so shell output matches on every machine.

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

### Command line

```
HARNESS [-m MODE] [-S] [-b BINARY] [-c FILE] [-o DIR] [-u] [-x] [-v] [CASE...]
HARNESS setup
```

Runs the named cases of the cases file, all of them when none are named,
in the file's order. `-b` app executable (default `Subject#binary`), `-c`
cases file (default `cases.yml`), `-o` output directory (default `out`),
`-u` write goldens, `-x` stop at the first failure, `-v` verbose. Exit
status: 0 all passed, 1 a case failed, 2 usage or cases-file error. Each
case writes `out/<case>/`: the app's log, `fifo.log` with every line the
FIFO got, the shots and `<shot>.diff.png` on mismatch. A failed `expect`
names the last line it passed over. `setup` lets the executable take window
screenshots in `kde` mode; run it once per executable path.

The app gets `POLTERGEIST_FIFO`, a FIFO its commands signal the harness
through (`echo LINE > "$POLTERGEIST_FIFO"`, awaited by `expect LINE`), and
`POLTERGEIST_DIR`, the case's output directory. In mode `sway` it also
gets `SWAYSOCK`, the nested sway's: a case's command can ask it for the
window's state (`swaymsg -t get_tree`).

### Cases file

`cases.yml` maps each case name (letters, digits, `_`, `.`, `-`) to its
keys and its `steps`, a list of strings; `#` starts a comment. Quote a
string that holds `: ` or ` #`; single quotes keep backslashes for the
escapes below. Coordinates are logical pixels in the window's client
area. Goldens live next to the cases file: a mode's own in
`goldens/<mode>/<case>/<shot>.png`, else the shared
`goldens/<case>/<shot>.png`. `-u` writes the mode's own.

| Key                        | Meaning                             | Default    |
|----------------------------|-------------------------------------|------------|
| `at: X Y`                  | position of the client area         | `100 100`  |
| `timeout: SECONDS`         | limit for the whole case            | `30`       |
| `modes: [MODE, …]`         | runs only in these modes            | every mode |
| `layout: LAYOUT [VARIANT]` | xkb keyboard layout, sway mode only | `us`       |
| `steps: [STEP, …]`         | the steps below, in order           |            |

`Poltergeist::Harness::Terminal` adds:

| Key               | Meaning                                             | Default                 |
|-------------------|-----------------------------------------------------|-------------------------|
| `size: COLSxROWS` | terminal size                                       | `80x24`                 |
| `font: NAME`      | font; a path with `/` is relative to the cases file | `Terminal#default_font` |
| `run: COMMAND`    | shell command (`sh -c`)                             | `exec sleep infinity`   |

| Step                                                    | Meaning                                                                                                                                                                                         |
|---------------------------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `expect TEXT`                                           | waits for the line TEXT on the FIFO                                                                                                                                                             |
| `type TEXT`                                             | types TEXT                                                                                                                                                                                      |
| `key COMBO...`                                          | presses combinations: `ctrl+shift+c`, `Return`                                                                                                                                                  |
| `press KEY` / `release KEY`                             | holds or releases a key                                                                                                                                                                         |
| `move X Y`                                              | moves the pointer                                                                                                                                                                               |
| `click [BUTTON] [COUNT] [on TEXT]`                      | clicks (`left`, `middle`, `right`; default `left 1`), on what TEXT describes                                                                                                                    |
| `point TEXT`                                            | moves the pointer to what TEXT describes                                                                                                                                                        |
| `down [BUTTON]` / `up [BUTTON]`                         | presses or releases a button                                                                                                                                                                    |
| `drag X1 Y1 X2 Y2 [BUTTON]`                             | drags from the first point to the second                                                                                                                                                        |
| `scroll DY [DX]`                                        | wheel clicks; positive is down or right                                                                                                                                                         |
| `swipe DY [DX]`                                         | two fingers flick DY pixels down and DX right on a touchpad, then lift                                                                                                                          |
| `preedit TEXT`                                          | an input method shows TEXT as preedit text (sway only)                                                                                                                                          |
| `commit TEXT`                                           | an input method commits TEXT (sway only)                                                                                                                                                        |
| `sleep MS`                                              | waits                                                                                                                                                                                           |
| `settle`                                                | waits until the window stops changing                                                                                                                                                           |
| `blinks [MS]`                                           | the window changes and comes back to a look it had within MS (2000)                                                                                                                             |
| `steady [MS]`                                           | the window does not change for MS (1500)                                                                                                                                                        |
| `changes [MS]`                                          | the window changes within MS (1000), as while something still moves                                                                                                                             |
| `shoot NAME [tolerance=N] [pixels=N] [mask=X,Y,W,H]...` | screenshots and compares with the golden                                                                                                                                                        |
| `clipboard TEXT`                                        | the clipboard equals TEXT within 3 s                                                                                                                                                            |
| `copy TEXT`                                             | puts TEXT on the clipboard                                                                                                                                                                      |
| `resize WIDTH HEIGHT`                                   | resizes the client area                                                                                                                                                                         |
| `title TEXT`                                            | the window title equals TEXT within 3 s                                                                                                                                                         |
| `window normal\|maximized\|fullscreen\|minimized`       | the window is in that state within 3 s; sway's floating windows are only normal or fullscreen                                                                                                   |
| `unfocus`                                               | no window of the app has the keyboard focus until the next step that types or presses a key: KDE activates the desktop; sway shows an empty workspace, so shots there see nothing of the window |
| `free-focus`                                            | typing steps no longer give the window the keyboard focus first: keys go where the desktop sends them, such as to a dock of the app, until `focus`                                              |
| `focus`                                                 | gives the window the keyboard focus, and typing steps give it again                                                                                                                             |
| `reserved EDGE`                                         | docks keep more of EDGE (`top`, `right`, `bottom`, `left`) off other windows than when the case started; `none`: no more than then                                                              |
| `attention`                                             | the window asks for attention (urgent) within 3 s                                                                                                                                               |
| `close`                                                 | closes the window; the app must exit                                                                                                                                                            |
| `exit [CODE]`                                           | the app exits, optionally with status CODE                                                                                                                                                      |
| `see TEXT`                                              | the window looks as the statement TEXT says                                                                                                                                                     |

Text arguments decode `\n`, `\r`, `\t`, `\e`, `\s`, `\\`, `\xHH` and
`\u{H...}`.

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

### Judged steps

`see`, `point` and `click … on` ask a model about a screenshot of the
settled window instead of comparing pixels, for screens that differ
slightly between runs and for targets without fixed coordinates. They
need a judge: require the TypeSafe Jev one, which reads
`TYPESAFE_API_KEY` and optionally `TYPESAFE_DEFAULT_MODEL` (default
`jev-latest`) and `TYPESAFE_BASE_URL`.

```crystal
require "poltergeist/harness/jev"

exit Poltergeist::Harness.run(ARGV, MyApp.new)
```

`see TEXT` passes when the probability that the statement holds reaches
the threshold (0.7 by default). `point TEXT` asks whether TEXT is
visible and where; it fails below the threshold and otherwise moves the
pointer to the center of the box. `click on TEXT` points and then
clicks. Set another threshold, key, model or base URL with
`Poltergeist::Harness.judge = Poltergeist::Harness::Jev.new(0.8, model: "jev-latest")`.
Each judged step is one paid API call and needs the network; describe a
single target ("the Save button in the toolbar").

```yaml
save:
  steps:
    - click on the File menu
    - click on the Save item
    - see a dialog asks for a file name
```

## MCP server

`poltergeist-mcp` gives AI agents nested sessions and the running KDE
Plasma desktop over the Model Context Protocol (stdio): they start
programs, look at screenshots, type, click and use the clipboard.

Install a release's `poltergeist-X.Y.Z.run` (`--prefix ~/.local` for your account only) or build it:

```
make build               # or: crystal build --release src/poltergeist/mcp/main.cr -o poltergeist-mcp
poltergeist-mcp          # serve on stdio
poltergeist-mcp check    # what works on this machine
poltergeist-mcp setup    # let this executable take live screenshots
poltergeist-mcp watch SOCKET [SESSION]  # stream what a server's sessions show
poltergeist-mcp close SOCKET [SESSION]  # close one of them
```

`packager build .` builds the static release archives (`make stage-static` in an Alpine container, podman by default).

`POLTERGEIST_WIDTH`, `POLTERGEIST_HEIGHT` and `POLTERGEIST_LAYOUT` set the
defaults of nested sessions; `POLTERGEIST_LIVE=off` refuses live ones.

| Tool                                       | Does                                                                                        |
|--------------------------------------------|---------------------------------------------------------------------------------------------|
| `session_open`, `session_close`, `status`  | opens a `nested` (default) or `live` session, closes it, lists them                         |
| `configure`                                | changes a nested session's layout or scale, runs a sway command                             |
| `launch`, `program_log`, `program_stop`    | starts a program and waits for its window, shows its output, ends it                        |
| `windows`, `window`                        | lists windows; focuses, places, closes one or changes its state                             |
| `screenshot`                               | the desktop, a window or a region, once it holds still                                      |
| `input`                                    | a list of steps: text, keys, clicks, drags, wheel, touchpad, touch, pen, input method       |
| `drop`                                     | drags files or text into a window (nested)                                                  |
| `clipboard_read`, `clipboard_write`        | the clipboard or the primary selection, as text                                             |
| `wait`                                     | until a window opens, closes or has the focus, or a program prints a text or ends           |

Positions are logical desktop pixels, or pixels of a screenshot whose
number is passed as `shot`. A nested session has a D-Bus session bus of
its own, so a single-instance program opens there instead of handing over
to its copy on the desktop.

In a live session keys go only to the window the agent names and its
dialogs, and a button is pressed only once the pointer is where it was
sent; on a locked screen nothing is sent. A real Escape press stops the
session; another one opens only when the agent says the user agreed.

A client's own interface can show the sessions: the tool `viewer`, hidden
from the model, returns the path of a socket, which `POLTERGEIST_SOCKET`
sets. `watch` copies a line of JSON
from it whenever something changed, with `sessions`, the pictured `session`,
the `revision` of its picture and the `png` in base64.

The [plugin](plugin/README.md) sets all of this up in Claude Code and Pi.

Other programs can serve the same tools:
`require "poltergeist/mcp"` and `Poltergeist::MCP.serve`.

## Errors

`Poltergeist::Error` when sway is missing, fails to start, refuses a
command, a drag cannot start, `/dev/uinput` is not writable or the
connection breaks; `Poltergeist::Stopped` after the stop key;
`ArgumentError` for bad sizes, unknown layouts, text the layout cannot
type, fingers that are not down or a pen button pressed away from the
screen.
