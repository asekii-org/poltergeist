require "./harness"
require "./mcp/server"

# Serves nested sessions and the running desktop to AI agents over the
# Model Context Protocol: they start programs, see screenshots, type, click
# and read the clipboard. The tools are listed in guides/mcp.md.
module Poltergeist::MCP
  # Serves newline-delimited JSON-RPC on *input* and *output* until *input*
  # ends, then closes every session.
  def self.serve(input : IO = STDIN, output : IO = STDOUT) : Nil
    Server.new(output).run(input)
  end
end
