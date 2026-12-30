require "./reaper"

# :nodoc:
# A D-Bus session bus of a nested session's own.
#
# On the user's bus a single-instance program would hand over to its copy
# on the real desktop, and its window would open there.
class Poltergeist::MCP::Bus
  getter address : String

  @process : Process

  # Starts the bus; services it activates get *env*.
  def initialize(env : Hash(String, String?))
    @process = begin
      Process.new("dbus-daemon", ["--session", "--nofork", "--nopidfile", "--print-address=1"],
        env: env, output: Process::Redirect::Pipe)
    rescue ex : IO::Error
      raise Failure.new("cannot start dbus-daemon: #{ex.message}")
    end
    Reaper.process(@process.pid.to_i64)
    @address = @process.output.gets || ""
    return unless @address.empty?
    close
    raise Failure.new("dbus-daemon did not start")
  end

  def close : Nil
    @process.terminate unless @process.terminated?
    @process.wait
  rescue RuntimeError
    # it ended in between
  end
end
