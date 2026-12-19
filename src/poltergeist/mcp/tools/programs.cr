require "./instructions"

module Poltergeist::MCP::Tools
  PROGRAMS = [
    Tool.new("launch", "Start a program in a session and wait for its window. Its output goes to a log (program_log).",
      <<-JSON, ["command"]) do |sessions, args, reply|
      {"command": {"type": "array", "items": {"type": "string"}, "minItems": 1, "description": "Program and arguments; no shell."},
       "cwd": {"type": "string", "description": "Working directory."},
       "env": {"type": "object", "additionalProperties": {"type": "string"}, "description": "Extra environment variables, such as HOME to keep it off the user's settings."},
       "wait": {"type": "number", "default": 10, "description": "Seconds to wait for a new window, 0 to 120; 0 does not wait."},
       #{SESSION}}
      JSON
      session = sessions.get(args.string?("session"))
      wait = args.seconds("wait", 10, 120)
      before = session.desktop.windows.map(&.id)
      program = session.launch(args.strings("command"), args.map("env"), args.string?("cwd"))
      opened = [] of View
      deadline = Time.instant + wait
      while Time.instant < deadline
        opened = session.desktop.windows.reject { |window| before.includes?(window.id) }
        break unless opened.empty?
        # a launcher may hand over to another process and end well
        break if program.status.try { |status| !status.success? }
        reply.wait(50.milliseconds)
      end
      lines = ["program #{program.describe}"]
      opened.each { |window| lines << "window #{window.describe}" }
      if opened.empty? && wait.positive?
        lines << "no new window; its output:" << (program.tail(20).presence || "(none)")
      end
      reply.text(lines.join('\n'))
    end,
    Tool.new("program_log", "The end of what a launched program printed, and whether it still runs.",
      <<-JSON, ["pid"], reads: true) do |sessions, args, reply|
      {"pid": {"type": "integer", "description": "Process id launch returned."},
       "lines": {"type": "integer", "default": 50},
       #{SESSION}}
      JSON
      program = sessions.get(args.string?("session")).program(args.int("pid"))
      reply.text(program.describe)
      reply.text(program.tail((args.int?("lines") || 50).clamp(1, 2000)).presence || "(no output)")
    end,
    Tool.new("program_stop", "End a program that launch started.", <<-JSON, ["pid"], destroys: true) do |sessions, args, reply|
      {"pid": {"type": "integer", "description": "Process id launch returned."},
       #{SESSION}}
      JSON
      program = sessions.get(args.string?("session")).program(args.int("pid"))
      program.stop
      reply.text(program.describe)
    end,
  ]
end
