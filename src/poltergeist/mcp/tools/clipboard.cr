require "./instructions"

module Poltergeist::MCP::Tools
  private PRIMARY = %("primary": {"type": "boolean", "default": false, "description": "The primary selection, which the middle button pastes, instead of the clipboard."})

  CLIPBOARD = [
    Tool.new("clipboard_read", "The text on the session's clipboard and the MIME types it is offered in. " \
                               "On the live desktop it is the user's own: read it only when the task needs it.",
      "{#{PRIMARY}, #{SESSION}}", reads: true) do |sessions, args, reply|
      clipboard = sessions.get(args.string?("session")).desktop.clipboard(args.bool("primary"))
      mimes = clipboard.mimes
      if mimes.empty?
        reply.text("empty")
      else
        reply.text("offered as #{mimes.join(", ")}")
        reply.text(clipboard.text || "(no text)")
      end
    end,
    Tool.new("clipboard_write", "Put text on the session's clipboard, to paste with input.", <<-JSON, ["text"], destroys: true) do |sessions, args, reply|
      {"text": {"type": "string"}, #{PRIMARY}, #{SESSION}}
      JSON
      text = args.string("text")
      sessions.get(args.string?("session")).desktop.clipboard(args.bool("primary")).text = text
      reply.text("wrote #{text.size} characters")
    end,
  ]
end
