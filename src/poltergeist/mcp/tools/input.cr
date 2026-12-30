require "./instructions"

module Poltergeist::MCP::Tools
  private BUTTONS = {"left", "middle", "right", "back", "forward"}

  # :nodoc:
  # One kind of step of the `input` tool: the arguments it takes besides
  # `action`, whether it sends keys, and what it does.
  private record Step, takes : Array(String), keys : Bool, run : Proc(StepContext, Args, Nil)

  # :nodoc:
  # What the steps of one call share.
  private record StepContext, session : Session, shot : Shot?, window : View?, reply : Reply do
    delegate input, desktop, to: session

    def position(args : Args, x : String = "x", y : String = "y") : {Int32, Int32}
      Tools.position(args, desktop, shot, x, y)
    end

    # Moves the pointer to the step's control or position when it has one.
    def aim(args : Args) : Nil
      placed = args.has?("x") || args.has?("y")
      if name = args.string?("on")
        args.fail("give on or x and y, not both") if placed
        input.move(*desktop.accessibility.point(*control(name)))
      elsif placed
        input.move(*position(args))
      end
    end

    # How long a control may take to appear, as after a click that opens a
    # menu.
    private APPEARS = 2.seconds

    # Clicks the step's control or position.
    def click(args : Args, count : Int32) : Nil
      button = button(args)
      if (name = args.string?("on")) && args.strings("mods").empty? && button == Harness::Device::BTN_LEFT && count == 1
        view, control = control(name)
        return operate(view, control) unless control.exact
      end
      aim(args)
      holding(args) { input.click(button, count) }
    end

    # Does what a click on *control* does, for a program that does not tell
    # where it is.
    private def operate(view : View, control : Accessibility::Control) : Nil
      desktop.check_input
      desktop.focus(view) unless view.focused
      # a click there would only give it the focus
      return if control.focused? && control.field?
      desktop.accessibility.press(control, reply)
      desktop.touch
    end

    # Returns the control *name* once it is there, and its window.
    private def control(name : String) : {View, Accessibility::Control}
      if window.nil? && desktop.is_a?(Desktops::Live)
        raise Failure.new("name the window: on the live desktop another one may have the focus")
      end
      deadline = Time.instant + APPEARS
      loop do
        # it may have moved, or given way to a dialog
        view = session.window_or_focused(window.try(&.id))
        if found = desktop.accessibility.find(view, name, reply)
          raise Failure.new("#{found.describe} cannot be used now") if found.interactive? && !found.enabled?
          return {view, found}
        end
        missing(view, name) if Time.instant >= deadline
        reply.wait(50.milliseconds)
      end
    end

    private def missing(view : View, name : String) : NoReturn
      similar = desktop.accessibility.similar(view, name, reply)
      hint = similar.empty? ? "call controls to list them" : "names must match whole, there are:\n#{Accessibility.describe(similar)}"
      raise Failure.new("#{view.title.inspect} has no control #{name.inspect}; #{hint}")
    end

    def button(args : Args) : UInt16
      Harness::Input.button(args.choice("button", BUTTONS, "left"))
    end

    # Holds the step's modifiers while the block runs.
    def holding(args : Args, & : ->) : Nil
      mods = args.strings("mods")
      mods.each { |mod| args.fail("unknown modifier #{mod}") unless Harness::Keymap::MODIFIERS.has_key?(mod) }
      desktop.check_keys(nil) unless mods.empty? || desktop.is_a?(Desktops::Live)
      mods.each { |mod| input.key(mod, true) }
      begin
        yield
      ensure
        mods.reverse_each { |mod| input.key(mod, false) }
      end
    end
  end

  private STEPS = {
    "type" => Step.new(["text"], true, ->(on : StepContext, args : Args) { on.input.type(args.string("text")) }),
    "key"  => Step.new(["keys"], true, ->(on : StepContext, args : Args) do
      args.string("keys").split.each { |combo| on.input.combo(combo) }
    end),
    "key_down" => Step.new(["keys"], true, ->(on : StepContext, args : Args) do
      args.string("keys").split.each { |key| on.input.key(key, true) }
    end),
    "key_up" => Step.new(["keys"], false, ->(on : StepContext, args : Args) do
      args.string("keys").split.each { |key| on.input.key(key, false) }
    end),
    "move" => Step.new(["on", "x", "y"], false, ->(on : StepContext, args : Args) do
      args.has?("on") ? on.aim(args) : on.input.move(*on.position(args))
    end),
    "click" => Step.new(["on", "x", "y", "button", "count", "mods"], false, ->(on : StepContext, args : Args) do
      count = args.int?("count") || 1
      args.fail("count must be 1 to 10") unless count.in?(1..10)
      args.fail("give on or x and y, not both") if args.has?("on") && (args.has?("x") || args.has?("y"))
      on.click(args, count)
    end),
    "button_down" => Step.new(["on", "x", "y", "button"], false, ->(on : StepContext, args : Args) do
      on.aim(args)
      on.input.button_down(on.button(args))
    end),
    "button_up" => Step.new(["on", "x", "y", "button"], false, ->(on : StepContext, args : Args) do
      on.aim(args)
      on.input.button_up(on.button(args))
    end),
    "drag" => Step.new(["x", "y", "to_x", "to_y", "button", "mods"], false, ->(on : StepContext, args : Args) do
      from = on.position(args)
      to = on.position(args, "to_x", "to_y")
      on.holding(args) { on.input.drag(from, to, on.button(args)) }
    end),
    "wheel" => Step.new(["on", "x", "y", "dx", "dy", "mods"], false, ->(on : StepContext, args : Args) do
      on.aim(args)
      on.holding(args) { on.input.scroll(args.int?("dy") || 0, args.int?("dx") || 0) }
    end),
    "swipe" => Step.new(["on", "x", "y", "dx", "dy"], false, ->(on : StepContext, args : Args) do
      on.aim(args)
      on.input.swipe(args.int?("dy") || 0, args.int?("dx") || 0)
    end),
    "touch" => Step.new(["points"], false, ->(on : StepContext, args : Args) do
      touch = on.desktop.live("touch").touch
      points = points(on, args)
      points.size == 1 ? touch.tap(*points.first) : touch.swipe(points)
    end),
    "pen" => Step.new(["points", "pressure"], false, ->(on : StepContext, args : Args) do
      on.desktop.live("pen").tablet.stroke(points(on, args), args.float?("pressure") || 1.0)
    end),
    "preedit" => Step.new(["text"], false, ->(on : StepContext, args : Args) do
      method(on).preedit(args.string("text"))
    end),
    "commit" => Step.new(["text"], false, ->(on : StepContext, args : Args) do
      method(on).commit(args.string("text"))
    end),
    "sleep" => Step.new(["ms"], false, ->(on : StepContext, args : Args) do
      ms = args.int("ms")
      args.fail("ms must be 0 to 30000") unless ms.in?(0..30_000)
      on.reply.wait(ms.milliseconds)
    end),
  }

  # Returns the desktop positions of the step's `points`.
  protected def self.points(on : StepContext, args : Args) : Array({Int32, Int32})
    points = args.points("points").map { |(x, y)| point(x, y, on.desktop, on.shot) }
    args.fail("points is empty") if points.empty?
    points
  end

  protected def self.method(on : StepContext) : InputMethod
    method = on.desktop.nested("an input method").input_method
    raise Failure.new("no text field takes input method text") unless method.active?
    method
  end

  # Runs *steps*; names the failed one and lets go of everything held.
  private def self.perform(on : StepContext, steps : Array(Args), window : View?) : Nil
    planned = steps.map do |args|
      name = args.string("action")
      step = STEPS[name]? || args.fail("unknown action #{name}; there are #{STEPS.keys.join(", ")}")
      args.allow(["action"] + step.takes)
      {step, args}
    end
    if planned.any? { |step, args| step.keys || args.has?("mods") }
      on.desktop.check_keys(window)
    end
    recorder = on.session.recorder
    recorder.try(&.start_input(window))
    done = [] of Macro::Arguments
    planned.each_with_index(1) do |(step, args), index|
      on.reply.wait(Time::Span.zero)
      recorded = recorder.try(&.input_step(args.values, window, on.reply) { |x, y| on.position(args, x, y) })
      if recorded && args.has?("points")
        recorded["points"] = JSON::Any.new(points(on, args).map { |(x, y)| JSON::Any.new([x, y].map { |each| JSON::Any.new(each.to_i64) }) })
      end
      step.run.call(on, args)
      done << recorded if recorded
    rescue ex
      on.input.release_all
      raise ex if ex.message.try(&.starts_with?("step "))
      raise Failure.new("step #{index} of #{steps.size} (#{args.string("action")}) failed#{", the ones before it were done" if index > 1}: #{ex.message}")
    end
  ensure
    recorder.add_input(done, window) if recorder && done
  end

  INPUT = [
    Tool.new("input", "Type, press keys, point, click, drag and scroll as a person would: runs steps in order, stops at the first that fails. " \
                      "Batch what needs no look in between, and pass show to see the result. On the live desktop window is required for keys.",
      <<-JSON, ["steps"], destroys: true) do |sessions, args, reply|
      {"window": {"type": "string", "description": "Window to focus first: id, app id, or part of the title."},
       "steps": {"type": "array", "minItems": 1, "items": {"type": "object", "required": ["action"], "additionalProperties": false, "properties": {
         "action": {"type": "string", "enum": #{STEPS.keys.to_json}, "description": "type: text. key: keys. key_down, key_up: keys. on names a control instead of x y. move: x y. click: [x y] [button] [count] [mods]. button_down, button_up: [x y] [button]. drag: x y to_x to_y [button] [mods]. wheel: [x y] dy dx notches [mods]. swipe: [x y] dy dx pixels, two fingers on a touchpad. touch: points, a tap or a swipe, live only. pen: points [pressure], live only. preedit, commit: text from an input method, nested only. sleep: ms."},
         "text": {"type": "string", "description": "Typed with the keyboard layout; for characters it lacks use commit, or clipboard_write and paste."},
         "keys": {"type": "string", "description": "Space-separated combinations of shift, ctrl, alt, super, altgr and an xkb key name: `ctrl+shift+c`, `Return`, `Down Down Tab`, `alt+F4`."},
         "on": {"type": "string", "description": "Control to point at, by its whole name as controls lists it, such as `Save` or `button Save`; waits up to 2 s for it to appear."},
         "x": {"type": "number"}, "y": {"type": "number"}, "to_x": {"type": "number"}, "to_y": {"type": "number"},
         "button": {"type": "string", "enum": #{BUTTONS.to_json}, "default": "left"},
         "count": {"type": "integer", "default": 1, "description": "2 is a double click."},
         "mods": {"type": "array", "items": {"type": "string", "enum": #{Harness::Keymap::MODIFIERS.keys.to_json}}, "description": "Held meanwhile."},
         "dx": {"type": "integer", "description": "Positive scrolls right."}, "dy": {"type": "integer", "description": "Positive scrolls down."},
         "points": {"type": "array", "items": {"type": "array", "items": {"type": "number"}, "minItems": 2, "maxItems": 2}},
         "pressure": {"type": "number", "default": 1, "description": "0 to 1."},
         "ms": {"type": "integer"}}}},
       #{SHOT},
       "show": {"type": "string", "enum": ["none", "window", "desktop"], "default": "none", "description": "Screenshot to return afterwards, once it holds still; window is the one given above."},
       #{SESSION}}
      JSON
      session = sessions.get(args.string?("session"))
      desktop = session.desktop
      shot = args.int?("shot").try { |id| sessions.shots.get(id, session.id) }
      view = args.choice("show", {"none", "window", "desktop"}, "none")
      window = args.string?("window").try { |name| session.window(name) }
      args.fail("show window needs window") if view == "window" && !window
      steps = args.objects("steps")
      args.fail("steps is empty") if steps.empty?
      desktop.focus(window) if window
      desktop.aimed = window
      perform(StepContext.new(session, shot, window, reply), steps, window)
      reply.text("did #{steps.size} step#{"s" if steps.size > 1}#{"; keys or buttons are still held" if session.input.held?}")
      desktop.warnings.each { |warning| reply.text("warning: #{warning}") }
      show(session, sessions.shots, reply, window: view == "window" ? window : nil) unless view == "none"
    end,
    Tool.new("drop", "Drag files or text from outside into a window, as from a file manager. Nested sessions only; for a drag inside a program use input.",
      <<-JSON, ["x", "y"], destroys: true) do |sessions, args, reply|
      {"x": {"type": "number", "description": "Where to drop."}, "y": {"type": "number"},
       "paths": {"type": "array", "items": {"type": "string"}, "description": "Absolute paths of files."},
       "text": {"type": "string"},
       #{SHOT},
       #{SESSION}}
      JSON
      session = sessions.get(args.string?("session"))
      nested = session.desktop.nested("drop")
      shot = args.int?("shot").try { |id| sessions.shots.get(id, session.id) }
      x, y = position(args, session.desktop, shot)
      paths = args.strings("paths")
      text = args.string?("text")
      args.fail("give paths or text") if paths.empty? && text.nil?
      paths.each { |path| args.fail("no file #{path}") unless Path[path].absolute? && File.exists?(path) }
      drag = nested.drag(0, 0, text: text, paths: paths.empty? ? nil : paths)
      begin
        drag.move_to(x, y)
        # the window answers whether it takes the data
        deadline = Time.instant + 1.second
        while drag.target.nil? && Time.instant < deadline
          reply.wait(20.milliseconds)
        end
        target = drag.target
        drag.drop
        drag.wait(2.seconds) { sleep 5.milliseconds }
      rescue ex
        drag.cancel rescue nil
        raise ex
      end
      raise Failure.new("the window there did not take the drop") unless drag.finished?
      reply.text("dropped as #{target || "unknown type"}, action #{drag.action}")
    end,
  ]
end
