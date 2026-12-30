require "./instructions"

module Poltergeist::MCP::Tools
  SESSIONS = [
    Tool.new("status", "Open sessions with their windows and programs, and what this machine supports.", "{}", reads: true) do |sessions, _, reply|
      sessions.all.each do |session|
        lines = ["#{session.id}: #{session.desktop.describe}"]
        session.desktop.windows.each { |window| lines << "  window #{window.describe}" }
        session.programs.each { |program| lines << "  program #{program.describe}" }
        reply.text(lines.join('\n'))
      end
      reply.text("no session is open") if sessions.all.empty?
      reply.text(Machine.report)
    end,
    Tool.new("session_open", "Open a desktop to run programs on. Mode nested (default) is a headless compositor " \
                             "of its own, with its own keyboard, pointer, clipboard and D-Bus session bus. Mode live is the user's real KDE Plasma " \
                             "desktop: only when they ask for it; they stop it with Escape.", <<-JSON) do |sessions, args, reply|
      {"mode": {"type": "string", "enum": ["nested", "live"], "default": "nested"},
       "width": {"type": "integer", "description": "Nested: output width in pixels; the user's setting, else 1280."},
       "height": {"type": "integer", "description": "Nested: output height in pixels; the user's setting, else 800."},
       "layout": {"type": "string", "description": "Nested: xkb keyboard layout, such as us, de or fr; the user's setting, else us."},
       "variant": {"type": "string", "description": "Nested: xkb layout variant."},
       "visible": {"type": "boolean", "description": "Nested: show it as a window so the user can watch; the user's setting, else false."},
       "cursor": {"type": "boolean", "default": true, "description": "Nested: show the pointer in screenshots."},
       "accessibility": {"type": "boolean", "description": "Nested: have programs report their controls, for controls and on; the user's setting, else true. False runs them as without a screen reader, to measure speed or rule out its influence."},
       "resume": {"type": "boolean", "default": false, "description": "Live: go on after the user stopped the last live session; only once they agreed."}}
      JSON
      session = if args.choice("mode", {"nested", "live"}, "nested") == "live"
                  sessions.open_live(args.bool("resume"))
                else
                  default_width, default_height = Settings.size
                  width = args.int?("width") || default_width
                  height = args.int?("height") || default_height
                  args.fail("width and height must be 1 to 8192") unless width.in?(1..8192) && height.in?(1..8192)
                  sessions.open_nested(width, height, args.string?("layout") || Settings.layout, args.string?("variant") || "",
                    args.bool("visible", Settings.visible?), args.bool("cursor", true), args.bool("accessibility", Settings.accessibility?))
                end
      reply.text("#{session.id}: #{session.desktop.describe}")
    end,
    Tool.new("session_close", "Close a session and end the programs started in it.",
      "{#{SESSION}}", destroys: true) do |sessions, args, reply|
      session = sessions.get(args.string?("session"))
      sessions.close(session)
      reply.text("closed #{session.id}")
    end,
    Tool.new("configure", "Change a nested session: keyboard layout, output scale (HiDPI), or run a sway command.", <<-JSON) do |sessions, args, reply|
      {"layout": {"type": "string", "description": "xkb keyboard layout."},
       "variant": {"type": "string", "description": "xkb variant of layout."},
       "scale": {"type": "number", "description": "Output scale, such as 1.5 or 2."},
       "sway": {"type": "string", "description": "sway command, such as `workspace 2` or `[con_id=5] floating enable`."},
       #{SESSION}}
      JSON
      desktop = sessions.get(args.string?("session")).desktop
      nested = desktop.nested("configure")
      if layout = args.string?("layout")
        desktop.as(Desktops::Nested).layout(layout, args.string?("variant") || "")
      end
      args.float?("scale").try { |scale| nested.scale = scale }
      args.string?("sway").try { |command| nested.command(command) }
      reply.text(desktop.describe)
    end,
  ]
end
