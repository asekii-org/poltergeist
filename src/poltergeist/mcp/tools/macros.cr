require "../recorder"
require "./instructions"

module Poltergeist::MCP::Tools
  # :nodoc:
  # Replays a macro on a session.
  class Player
    # How long a window named by a step may take to appear.
    private APPEARS = 10.seconds
    # A step waits for the picture to hold still this long, but no longer
    # than the other: programs need a moment to take what was sent.
    private QUIET   = 100.milliseconds
    private RESTING = 1.second

    # How many programs ran before.
    @launched : Int32

    def initialize(@sessions : Sessions, @session : Session, @macro : Macro, @values : Hash(String, String), @reply : Reply)
      @launched = @session.programs.size
    end

    # Opens the kind of session *wanted* asks for; *visible* shows it as a
    # window.
    def self.open(sessions : Sessions, wanted : Macro, reply : Reply, visible : Bool = false) : Session
      args = wanted.session.reject("scale")
      args["visible"] = JSON::Any.new(true) if visible
      before = sessions.all.dup
      Tools.find("session_open").call(sessions, Args.new(args), Reply.new)
      session = (sessions.all - before).first
      if scale = wanted.session["scale"]?
        scale = {"session" => JSON::Any.new(session.id), "scale" => scale}
        Tools.find("configure").call(sessions, Args.new(scale), Reply.new)
      end
      session
    end

    # Runs every step; yields each one's number and text once it is done.
    # Raises `Failure` with the number of the one that failed.
    def run(& : Int32, String ->) : Nil
      @macro.steps.each_with_index(1) do |step, number|
        @reply.wait(Time::Span.zero)
        # described before the values go in: one may be a password
        begin
          perform(step.name, Macro.insert(step.args, @values))
        rescue ex : Failure | Error | Harness::DBus::Error | Harness::Input::Error
          raise Failure.new("step #{number} of #{@macro.steps.size} (#{step.describe}) failed: #{ex.message}")
        end
        yield number, step.describe
      end
    end

    private def perform(name : String, args : Macro::Arguments) : Nil
      if STEPS.has_key?(name)
        window = args.delete("window")
        steps = [JSON::Any.new(args.merge({"action" => JSON::Any.new(name)}))]
        args = Macro::Arguments{"steps" => JSON::Any.new(steps)}
        args["window"] = window if window
        name = "input"
      elsif name != "input" && !Recorder::TOOLS.includes?(name)
        raise Failure.new("a macro cannot do that; there are #{(STEPS.keys + ["input"] + Recorder::TOOLS.to_a).join(", ")}")
      end
      if number = args.delete("program").try(&.as_i?)
        program = @session.programs[@launched + number - 1]? if number > 0
        args["pid"] = JSON::Any.new((program || raise Failure.new("the macro launched no program #{number}")).pid)
      end
      args["session"] = JSON::Any.new(@session.id)
      rest(args["window"]?.try(&.as_s?)) if name == "input"
      Tools.find(name).call(@sessions, Args.new(args), @reply.quiet)
    end

    # Waits until *window* is there and the program took the last step.
    private def rest(window : String?) : Nil
      deadline = Time.instant + APPEARS
      while window && @session.fitting(window).size != 1 && Time.instant < deadline
        @reply.wait(20.milliseconds)
      end
      deadline = Time.instant + RESTING
      while Time.instant < deadline
        # a live desktop does not tell when it changed
        changed = @session.desktop.changed_at || return @reply.wait(QUIET)
        left = QUIET - changed.elapsed
        return unless left.positive?
        @reply.wait(left)
      end
    end
  end

  MACROS = [
    Tool.new("record_start", "Record what you do in a session from now on as a macro, which replay repeats without a model. " \
                             "Start before launch, so that the macro starts the program too. End with wait on a control or a printed text: " \
                             "a replay only proves what it checks.",
      "{#{SESSION}}") do |sessions, args, reply|
      session = sessions.get(args.string?("session"))
      replaced = session.recorder
      session.recorder = Recorder.new(session,
        ->(shot : Int32, x : Float64, y : Float64) { sessions.shots.get(shot, session.id).locate(x, y) })
      reply.text("recording #{session.id}#{"; dropped the #{replaced.steps.size} steps recorded before" if replaced}")
      reply.text("#{session.programs.size} programs were started before and are not part of it") unless session.programs.empty?
    end,
    Tool.new("record_save", "Save what was recorded as a macro, before the session is closed. Leave out detours with drop.", <<-JSON, ["name"], destroys: true) do |sessions, args, reply|
      {"name": {"type": "string", "description": "Letters, digits, `_`, `.` and `-`."},
       "description": {"type": "string", "description": "What it does, in one line."},
       "values": {"type": "object", "additionalProperties": {"type": "string"}, "description": "Parts to choose at each replay, as name: text used now. The text becomes {{name}} wherever a step holds it, and the default."},
       "drop": {"type": "array", "items": {"type": "integer"}, "description": "Numbers of steps to leave out, as an earlier record_save listed them."},
       "scope": {"type": "string", "enum": ["project", "user"], "default": "project", "description": "project: .poltergeist/macros of the working folder's repository. user: for all of the user's projects."},
       "overwrite": {"type": "boolean", "default": false},
       #{SESSION}}
      JSON
      session = sessions.get(args.string?("session"))
      recorder = session.recorder || raise Failure.new("nothing is recorded; call record_start before the task")
      drop = args.ints("drop")
      wrong = drop.reject(&.in?(1..recorder.steps.size))
      args.fail("there are no steps #{wrong.join(", ")}, only 1 to #{recorder.steps.size}") unless wrong.empty?
      made = recorder.to_macro(args.string("name"), args.string?("description") || "", args.map("values"), drop)
      scope = args.choice("scope", {"project", "user"}, "project") == "user" ? Macro::Scope::User : Macro::Scope::Project
      path = made.write(scope, args.bool("overwrite"))
      kept = 0
      lines = recorder.steps.map_with_index(1) do |step, number|
        next "#{number}: dropped" if drop.includes?(number)
        kept += 1
        "#{number}: #{made.steps[kept - 1].describe}"
      end
      reply.text("saved #{path}\n#{lines.join('\n')}")
      typed = made.steps.any? { |step| step.name.in?("type", "commit", "input", "clipboard_write") }
      reply.text("typed text is in the file as it was typed#{", except for #{recorder.secrets.join(", ")}" unless recorder.secrets.empty?}") if typed
    end,
    Tool.new("macros", "The macros saved for this project and the user, with the values they take.", "{}", reads: true) do |_, _, reply|
      lines = Macro.files.map do |path|
        found = Macro.read(path)
        values = found.values.map { |key, default| default ? "#{key}=#{default.inspect}" : "#{key} (needed)" }
        String.build do |io|
          io << found.name
          io << ": " << found.description unless found.description.empty?
          io << " [" << values.join(", ") << ']' unless values.empty?
          io << " — " << found.steps.size << " steps, " << path
        end
      rescue ex : Failure
        ex.message || path
      end
      reply.text(lines.join('\n').presence || "no macros")
    end,
    Tool.new("replay", "Run a macro. It opens a session of its own and leaves it open, so you can look, go on from there, or take over at a step that failed; close it when done.",
      <<-JSON, ["name"], destroys: true) do |sessions, args, reply|
      {"name": {"type": "string", "description": "Name of the macro, or path of its file."},
       "values": {"type": "object", "additionalProperties": {"type": "string"}, "description": "The values it takes, over its defaults."},
       "show": {"type": "string", "enum": ["none", "desktop"], "default": "desktop", "description": "Screenshot to return at the end; one that fails always returns it."},
       "session": {"type": "string", "description": "Run it in this open session instead. A macro of the live desktop needs a live one."}}
      JSON
      found = Macro.find(args.string("name"))
      values = found.fill(args.map("values")) { }
      show = args.choice("show", {"none", "desktop"}, "desktop")
      given = args.string?("session")
      session = if given
                  sessions.get(given)
                elsif found.live?
                  raise Failure.new("#{found.name} was recorded on the live desktop; open a live session and pass it as session")
                else
                  Player.open(sessions, found, reply)
                end
      if found.live? && !session.desktop.is_a?(Desktops::Live)
        raise Failure.new("#{found.name} was recorded on the live desktop and needs a live session")
      end
      reply.text("replaying #{found.name} in #{session.id}")
      begin
        Player.new(sessions, session, found, values, reply).run { }
      rescue ex : Failure
        show(session, sessions.shots, reply) rescue nil
        raise ex
      end
      reply.text("did all #{found.steps.size} steps")
      show(session, sessions.shots, reply) unless show == "none"
    end,
  ]

  # Returns the tool *name*.
  def self.find(name : String) : Tool
    {SESSIONS, PROGRAMS, WINDOWS, INPUT, CLIPBOARD, MACROS, APP}.each do |tools|
      tools.each { |tool| return tool if tool.name == name }
    end
    raise Failure.new("unknown tool #{name}")
  end
end
