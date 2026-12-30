require "./reaper"

# :nodoc:
# A program started in a session, its output kept in a log file.
class Poltergeist::MCP::Program
  getter pid : Int64
  getter command : Array(String)
  getter log : String
  # Returns how the program ended, nil while it runs.
  getter status : Process::Status?

  @process : Process

  def initialize(@command : Array(String), env : Hash(String, String?), chdir : String?, @log : String)
    raise Failure.new("command is empty") if command.empty?
    @process = File.open(@log, "w") do |io|
      Process.new(command[0], command[1..], env: env, chdir: chdir, output: io, error: io)
    rescue ex : IO::Error
      raise Failure.new("cannot start #{command[0]}: #{ex.message}")
    end
    @pid = @process.pid.to_i64
    Reaper.process(@pid)
    spawn { @status = @process.wait }
  end

  def running? : Bool
    @status.nil?
  end

  # Returns the last *lines* lines the program printed.
  def tail(lines : Int32) : String
    File.read(@log).scrub.lines.last(lines).join('\n')
  end

  def describe : String
    "#{pid} #{command.join(' ')}: #{state}"
  end

  def state : String
    status = @status || return "running"
    status.normal_exit? ? "exited with status #{status.exit_code}" : "ended by signal #{status.exit_signal?}"
  end

  # Asks the program to end and kills it when it has not after 2 seconds.
  def stop : Nil
    Program.stop([self])
  end

  # Ends *programs* together, see `#stop`.
  def self.stop(programs : Array(Program)) : Nil
    {Signal::TERM, Signal::KILL}.each do |signal|
      programs.each(&.signal(signal))
      deadline = Time.instant + 2.seconds
      while programs.any?(&.running?) && Time.instant < deadline
        sleep 10.milliseconds
      end
    end
  end

  # Kills the program without giving it time to end.
  def kill : Nil
    signal(Signal::KILL)
  end

  protected def signal(signal : Signal) : Nil
    @process.signal(signal) if running?
  rescue RuntimeError
    # it ended in between
  end
end
