---
title: Live sessions
description: Drive the running desktop with keyboard, mouse, touch and pen.
tags: [live, uinput, input]
---

# Live sessions

`Poltergeist::Live` drives the running desktop through kernel input
devices (`/dev/uinput`): keyboard, mouse, touchpad, touchscreen and pen.
Input reaches whatever has focus, on any compositor. Check the target
window is focused before typing.

```crystal
Poltergeist::Live.open do |session|
  session.pointer.move_to(400, 300)
  session.pointer.click
  session.keyboard.type("hello")
  session.touch.tap(200, 200)
  session.tablet.stroke([{100, 100}, {200, 150}, {300, 100}], 0.7)
end
```

`Live.new(display = ENV["WAYLAND_DISPLAY"], layout: nil, variant: "",
stop: Key::Escape, settle: 500.milliseconds, pace: 4.milliseconds,
grab_wait: Time::Span.zero)`. Devices appear on first use, named
`poltergeist <kind> <pid>`; each waits *settle* for the compositor, each
report *pace*.

## Stopping

A real press of *stop* (nil for none) removes every device; later input
raises `Poltergeist::Stopped` (see [Errors](nested.md#errors)).
Keyboards plugged in during the session count too. `close` releases
everything and removes the devices.

## Devices

- `keyboard`: as in [nested sessions](nested.md#keyboard), with the
  compositor's keymap unless `layout:` names another.
- `pointer`: `move_to` in workspace coordinates, `move_by`, `wheel`;
  `scroll`/`scroll_end` move two fingers on a touchpad of its own, about
  a pixel a unit.
- `touch`: `down(x, y, finger)`, `move`, `up`, `down?`, `tap`,
  `swipe(points)`, ten fingers.
- `tablet`: `hover(x, y, tilt_x:, tilt_y:)`, `draw(x, y, pressure)`,
  `stroke(points, pressure)`, `lift`, `leave`, `press`/`release`
  (`StylusButton::Primary`, `Secondary`), `held?`, `near?`, `touching?`.
- `touch.area=`, `tablet.area=`: the `{x, y, width, height}` the
  compositor maps them to, when that is one screen of several.

`screens`, `x`, `y`, `width`, `height` describe the workspace.
`clipboard` and `primary_selection` work when the compositor has
ext- or wlr-data-control (KWin yes, GNOME no).

A move, the wheel or a press right after a button release waits 40 ms,
libinput's debounce window.

## Input sharing tools

A tool that grabs devices (EVIOCGRAB) decides where their input goes.
Poltergeist prints a note to stderr the first time; `grabbed` lists the
grabbed devices now. Such a tool grabs a new keyboard a moment late, so
keys sent first may go astray: `grab_wait` waits up to that long for the
grab. sshbridge with `input.ignore` leaves these devices alone.

While the tool sends your keyboard to another machine, the stop key does
not reach this one.

## Nested display

`Live.new(nested.display, layout: "us")` aims the Wayland side (screens,
clipboard) at a nested session; the devices stay kernel-wide.
