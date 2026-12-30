require "./instructions"

module Poltergeist::MCP::Tools
  private WINDOW = %("type": "string", "description": "Window id, app id, or part of the title.")

  # The long edge a screenshot is reduced to unless asked otherwise.
  private MAX_SIZE = 1568

  # Returns what is wrong with *control* of *window*, nil when it is there
  # and *holds* that text.
  private def self.lacking(session : Session, window : String?, control : String, holds : String?, reply : Reply) : String?
    view = session.window_or_focused(window)
    found = session.desktop.accessibility.find(view, control, reply)
    return "#{view.title.inspect} has no control #{control.inspect}" unless found
    "#{found.describe} does not hold #{holds.inspect}" if holds && !found.value.try(&.includes?(holds))
  rescue ex : Failure
    raise ex if reply.cancelled?
    ex.message || "no control #{control.inspect}"
  end

  # The most controls listed at once.
  private MAX_CONTROLS = 200

  # How long a picture has to stay the same to count as still.
  private QUIET = 100.milliseconds

  # Returns a picture from the block once it holds still, or the last one
  # after *limit*, and whether it held still.
  #
  # It does when nothing on *desktop* changed since `QUIET` before, or when
  # two pictures that far apart are the same: something else on the desktop
  # may keep moving, and not every desktop tells its changes.
  protected def self.settled(desktop : Desktop, reply : Reply, limit : Time::Span,
                             & : -> {Harness::Image, Harness::Rect}) : {Harness::Image, Harness::Rect, Bool}
    deadline = Time.instant + limit
    taken = Time.instant
    last = yield
    return {last[0], last[1], true} if limit.zero?
    loop do
      changed = desktop.changed_at
      current = !changed.nil? && changed < taken
      left = QUIET - (current && changed ? changed : taken).elapsed
      return {last[0], last[1], true} if current && !left.positive?
      return {last[0], last[1], false} if Time.instant >= deadline
      reply.wait(left)
      next if current
      again = Time.instant
      now = yield
      return {now[0], now[1], true} if now == last
      last, taken = now, again
    end
  end

  # Answers a picture of *window*, or of *region* or all of the desktop.
  protected def self.show(session : Session, shots : Shots, reply : Reply, *, window : View? = nil,
                          region : Harness::Rect? = nil, settle : Time::Span = 1.second,
                          max_size : Int32 = MAX_SIZE, path : String? = nil) : Nil
    desktop = session.desktop
    part = region ? desktop.clip(region) : desktop.area
    image, area, still = settled(desktop, reply, settle) do
      window ? desktop.shot(desktop.windows.find(&.id.== window.id) || raise Failure.new("the window is gone")) : {desktop.shot(part), part}
    end
    raise Failure.new("the window has no content to show") if image.width == 0 || image.height == 0
    if path
      raise Failure.new("path must be absolute") unless Path[path].absolute?
      image.write(path)
    end
    image = image.fit(max_size)
    session.seen = image
    shot = shots.add(session.id, area, image.width, image.height)
    png = IO::Memory.new
    image.write(png, Harness::Image::FAST)
    reply.text("screenshot #{shot.id}: #{shot.width}x#{shot.height}, shows #{area.width}x#{area.height} logical pixels at " \
               "#{area.x},#{area.y}#{"; still changing" unless still}#{"; full size saved to #{path}" if path}")
    reply.picture(png.to_slice)
  end

  # Returns the position of *args*' *x* and *y* on the desktop, read off
  # screenshot *shot* unless nil.
  protected def self.position(args : Args, desktop : Desktop, shot : Shot?, x : String = "x", y : String = "y") : {Int32, Int32}
    point(args.float?(x) || args.fail("#{x} is required"), args.float?(y) || args.fail("#{y} is required"), desktop, shot)
  end

  protected def self.point(x : Float64, y : Float64, desktop : Desktop, shot : Shot?) : {Int32, Int32}
    return shot.locate(x, y) if shot
    raise Failure.new("#{x},#{y} is outside the desktop") unless desktop.area.includes?(x.floor.to_i, y.floor.to_i)
    {x.floor.to_i, y.floor.to_i}
  end

  WINDOWS = [
    Tool.new("windows", "The session's windows: id, app id, title, pid, content area in logical desktop pixels, state, focus.",
      "{#{SESSION}}", reads: true) do |sessions, args, reply|
      windows = sessions.get(args.string?("session")).desktop.windows
      reply.text(windows.join('\n', &.describe).presence || "no windows")
    end,
    Tool.new("window", "Focus, place, change the state of, or close a window.", <<-JSON, ["window", "action"], destroys: true) do |sessions, args, reply|
      {"window": {#{WINDOW}},
       "action": {"type": "string", "enum": ["focus", "place", "state", "close"]},
       "x": {"type": "integer", "description": "place: left edge of the content; default unchanged."},
       "y": {"type": "integer", "description": "place: top edge."},
       "width": {"type": "integer", "description": "place: content width."},
       "height": {"type": "integer", "description": "place: content height."},
       "state": {"type": "string", "enum": ["normal", "maximized", "fullscreen", "minimized"], "description": "state: what to bring it to; nested windows are only normal or fullscreen."},
       #{SESSION}}
      JSON
      session = sessions.get(args.string?("session"))
      desktop = session.desktop
      view = session.window(args.string("window"))
      case action = args.choice("action", {"focus", "place", "state", "close"}, "")
      when "focus" then desktop.focus(view)
      when "place"
        area = view.area
        width = args.int?("width") || area.width
        height = args.int?("height") || area.height
        args.fail("width and height must be positive") unless width > 0 && height > 0
        desktop.place(view, args.int?("x") || area.x, args.int?("y") || area.y, width, height)
      when "state" then desktop.state(view, args.choice("state", Desktop::STATES, ""))
      else              desktop.close_window(view)
      end
      # the compositor and the program settle the new place together
      reply.wait(200.milliseconds)
      now = desktop.windows.find(&.id.== view.id)
      reply.text(now ? now.describe : "closed #{view.title.inspect}")
      reply.text("it is still open; it may be asking something") if action == "close" && now
    end,
    Tool.new("controls", "The buttons, fields, menus and texts a window reports: role, name, place in logical desktop pixels, state. " \
                         "Faster than a screenshot, and input can point at them by name with on. Programs may report few or none.",
      <<-JSON, reads: true) do |sessions, args, reply|
      {"window": {"type": "string", "description": "Window id, app id, or part of the title; the focused one by default."},
       "filter": {"type": "string", "description": "Only those whose role or name contains this."},
       #{SESSION}}
      JSON
      session = sessions.get(args.string?("session"))
      view = session.window_or_focused(args.string?("window"))
      controls = session.desktop.accessibility.controls(view, reply)
      raise Failure.new(Accessibility::SILENT % view.title.inspect) if controls.empty?
      lines = controls.map(&.describe)
      if filter = args.string?("filter").try(&.downcase)
        lines.select!(&.downcase.includes?(filter))
      end
      left = lines.size - MAX_CONTROLS
      lines = lines.first(MAX_CONTROLS) << "#{left} more; use filter" if left.positive?
      reply.text(lines.join('\n').presence || "no controls")
    end,
    Tool.new("screenshot", "Look at the desktop, a window, or a region. Waits until the picture holds still. " \
                           "Large pictures are reduced; zoom in with region to read small text or aim precisely.", <<-JSON, reads: true) do |sessions, args, reply|
      {"window": {#{WINDOW}},
       "region": {"type": "array", "items": {"type": "number"}, "minItems": 4, "maxItems": 4, "description": "[x, y, width, height] to show instead of a window."},
       #{SHOT},
       "settle": {"type": "number", "default": 1, "description": "Most seconds to wait for it to hold still, 0 to 30; 0 takes it at once."},
       "max_size": {"type": "integer", "default": #{MAX_SIZE}, "description": "Longest edge of the picture in pixels, 64 to 4096."},
       "path": {"type": "string", "description": "Also save it there in full size, as PNG; an absolute path."},
       #{SESSION}}
      JSON
      session = sessions.get(args.string?("session"))
      window = args.string?("window").try { |name| session.window(name) }
      region = args.numbers?("region", 4).try do |(x, y, width, height)|
        args.fail("region must have a positive size") unless width >= 1 && height >= 1
        if shot = args.int?("shot").try { |id| sessions.shots.get(id, session.id) }
          shot.locate(x, y, width, height)
        else
          Harness::Rect.new(x.round.to_i, y.round.to_i, width.round.to_i, height.round.to_i)
        end
      end
      args.fail("give window or region, not both") if window && region
      show(session, sessions.shots, reply, window: window, region: region, settle: args.seconds("settle", 1, 30),
        max_size: (args.int?("max_size") || MAX_SIZE).clamp(64, 4096), path: args.string?("path"))
    end,
    Tool.new("wait", "Wait until every given condition holds; fails after the timeout.", <<-JSON, reads: true) do |sessions, args, reply|
      {"window": {"type": "string", "description": "A window with this id, app id or part of the title is open."},
       "gone": {"type": "string", "description": "No window with this id, app id or part of the title is open."},
       "focused": {"type": "string", "description": "The window with this id, app id or part of the title has the keyboard focus."},
       "control": {"type": "string", "description": "The window, or the focused one, shows this control or text, by its whole name as controls lists it."},
       "holds": {"type": "string", "description": "The field control contains this text."},
       "clipboard": {"type": "string", "description": "The clipboard holds this text; to check a result a program shows but does not report, copy it first."},
       "pid": {"type": "integer", "description": "Program that log and exited are about."},
       "log": {"type": "string", "description": "The program has printed this text."},
       "exited": {"type": "boolean", "description": "The program has ended."},
       "timeout": {"type": "number", "default": 10, "description": "Seconds, 0 to 120."},
       #{SESSION}}
      JSON
      session = sessions.get(args.string?("session"))
      program = args.int?("pid").try { |pid| session.program(pid) }
      window, gone, focused = args.string?("window"), args.string?("gone"), args.string?("focused")
      log, exited = args.string?("log"), args.bool("exited")
      args.fail("log and exited need pid") if (log || exited) && !program
      control, holds = args.string?("control"), args.string?("holds")
      clipboard = args.string?("clipboard")
      args.fail("holds needs control") if holds && !control
      args.fail("give a condition") unless window || gone || focused || control || clipboard || log || exited
      deadline = Time.instant + args.seconds("timeout", 10, 120)
      loop do
        missing = [] of String
        missing << "window #{window.inspect} is not open" if window && session.fitting(window).empty?
        missing << "window #{gone.inspect} is still open" if gone && !session.fitting(gone).empty?
        if focused
          fitting = session.fitting(focused)
          # one of several may be about to close
          missing << "#{focused.inspect} fits #{fitting.size} windows" if fitting.size > 1
          missing << "window #{focused.inspect} has no focus" if fitting.size < 2 && !fitting.first?.try(&.focused)
        end
        if clipboard && (text = session.desktop.clipboard(false).text) != clipboard
          missing << "the clipboard holds #{text ? Accessibility.cut(text).inspect : "no text"}, not #{clipboard.inspect}"
        end
        lacking(session, window, control, holds, reply).try { |reason| missing << reason } if control
        if program
          missing << "#{program.pid} has not printed #{log.inspect}" if log && !File.read(program.log).scrub.includes?(log)
          missing << "#{program.pid} still runs" if exited && program.running?
        end
        break if missing.empty?
        raise Failure.new("timed out: #{missing.join("; ")}") if Time.instant >= deadline
        reply.wait(50.milliseconds)
      end
      # what the program does next may not show yet
      session.desktop.touch
      lines = session.desktop.windows.map { |each| "window #{each.describe}" }
      lines << "program #{program.describe}" if program
      reply.text(lines.join('\n').presence || "no windows")
    end,
  ]
end
