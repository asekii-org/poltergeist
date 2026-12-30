require "../mcp"
require "./replay"

USAGE = <<-TEXT
  usage: poltergeist-mcp          serve the Model Context Protocol on stdio
         poltergeist-mcp setup    let this executable take live screenshots (KDE Plasma)
         poltergeist-mcp check    show what works on this machine
         poltergeist-mcp watch SOCKET [SESSION]
                                  stream what a running server's sessions show
         poltergeist-mcp close SOCKET [SESSION]
                                  close one of its sessions
         poltergeist-mcp macros   list the macros of this project and the user
         poltergeist-mcp replay MACRO [-v NAME=VALUE]... [--visible] [--shot PATH] [--live [--yes]]
                                  repeat a macro, given by name or file, without a model
         poltergeist-mcp version  show the version
  TEXT

case ARGV.first?
when nil
  Poltergeist::MCP.serve
when "setup"
  executable = Process.executable_path || abort "cannot find the executable path"
  puts "wrote #{Poltergeist::Harness::Setup.install(executable)} for #{executable}"
when "check"
  puts Poltergeist::MCP::Machine.report
when "watch", "close"
  path = ARGV[1]? || abort USAGE
  begin
    Poltergeist::MCP::Viewer.ask(path, "#{ARGV[0]} #{ARGV[2]?}", STDOUT)
  rescue ex : Poltergeist::MCP::Failure
    abort ex.message
  end
when "macros", "replay"
  exit Poltergeist::MCP::Replay.run(ARGV)
when "version"
  puts Poltergeist::VERSION
when "help", "-h", "--help"
  puts USAGE
else
  STDERR.puts USAGE
  exit 2
end
