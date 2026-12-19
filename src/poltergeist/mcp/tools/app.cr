require "./instructions"

module Poltergeist::MCP::Tools
  # The tools of the client's own interface.
  APP = [
    Tool.new("viewer", "The path of the socket that `poltergeist-mcp watch PATH [SESSION]` streams the sessions from.",
      "{}", reads: true, app: true) do |sessions, _, reply|
      reply.text(sessions.viewer.path)
    end,
  ]
end
