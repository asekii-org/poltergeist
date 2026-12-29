# poltergeist

Drives keyboards, pointers, the clipboard, drag-and-drop and input
methods for testing Wayland programs, on Linux.

- **Nested sessions**: a headless [sway](https://swaywm.org) with a
  virtual keyboard and pointer; the program under test opens its windows
  there and can be screenshotted.
- **Live sessions**: the running desktop, through kernel input devices
  (keyboard, mouse, touchpad, touchscreen, pen), on any compositor.
- **Harness**: runs GUI apps through a cases file and compares their
  windows with golden screenshots.
- **MCP server**: lets AI agents start, see and drive GUI programs.

```crystal
require "poltergeist"

Poltergeist::Nested.open(1280, 800) do |session|
  session.export # windows opened from here on appear in the session

  window = MyApp::Window.new
  session.pointer.click
  session.keyboard.type("hello\n")
  session.keyboard.tap(:s, :control)
end
```

## Guides

- [Installation](guides/installation.md)
- [Nested sessions](guides/nested.md): keyboard, pointer, clipboard,
  drag and drop, input method, screenshots, errors
- [Live sessions](guides/live.md)
- [Harness](guides/harness.md): golden-screenshot GUI tests
- [MCP server](guides/mcp.md)
- [Claude Code and Pi plugin](plugin/README.md)

## License

MIT. The Wayland bindings are generated from protocol files with their own
notices: see [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES).
