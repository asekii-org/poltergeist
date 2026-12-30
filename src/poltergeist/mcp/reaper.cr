require "file_utils"

# :nodoc:
# Cleans up after a server that dies without a chance to: a shell in a
# session of its own holds the end of a pipe, and once the server is gone
# ends the processes and deletes the folders it was told about.
module Poltergeist::MCP::Reaper
  # Reads `pid PID START` and `folder PATH` lines. `done` says that the
  # server cleaned up itself. A process counts only with the start time it
  # was announced with, as its number may be another's by then.
  private SCRIPT = <<-'SH'
    pids=
    while read -r kind rest; do
      case $kind in
        pid) pids="$pids ${rest% *}:${rest#* }" ;;
        folder) set -- "$@" "$rest" ;;
        done) exit 0 ;;
      esac
    done
    runs() {
      [ "$(sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | cut -d ' ' -f 20)" = "$2" ]
    }
    for signal in TERM KILL; do
      left=
      for entry in $pids; do
        if runs "${entry%:*}" "${entry#*:}"; then
          kill -s "$signal" "${entry%:*}" 2>/dev/null
          left=1
        fi
      done
      [ -n "$left" ] || break
      sleep 1
    done
    rm -rf -- "$@"
    SH

  # The folders sessions make, as `File.tempname` names them: with the id of
  # the process that made them.
  private FOLDER = /\A\d{8}-(\d+)-\w+?poltergeist(-mcp)?\z/

  @@pipe : IO::FileDescriptor?

  # Ends the process *pid* should this one die.
  def self.process(pid : Int64) : Nil
    start = started(pid) || return
    tell("pid #{pid} #{start}")
  end

  # Deletes the folder *path* should this process die.
  def self.folder(path : String) : Nil
    tell("folder #{path}")
  end

  # Tells that everything was cleaned up.
  def self.done : Nil
    return unless pipe = @@pipe
    tell("done")
    @@pipe = nil
    pipe.close
  end

  # Deletes the folders in *dir* whose process is gone, as left by a crash
  # of a whole session.
  def self.sweep(dir : String = Dir.tempdir) : Nil
    Dir.each_child(dir) do |name|
      match = FOLDER.match(name) || next
      path = File.join(dir, name)
      info = File.info?(path, follow_symlinks: false) || next
      next unless info.directory? && info.owner_id == LibC.getuid.to_s
      FileUtils.rm_rf(path) unless started(match[1].to_i64)
    rescue File::Error
      # not ours to delete
    end
  rescue File::Error
  end

  # Returns when the process *pid* started, in clock ticks since the boot;
  # nil when there is none.
  private def self.started(pid : Int64) : String?
    # the name before may hold spaces and parentheses
    File.read("/proc/#{pid}/stat").rpartition(") ")[2].split[19]?
  rescue File::Error
    nil
  end

  private def self.tell(line : String) : Nil
    pipe = @@pipe ||= start || return
    pipe.puts(line)
    pipe.flush
  rescue IO::Error
    # it was killed; the server still cleans up itself
    @@pipe = nil
  end

  # Starts the shell; in a session of its own, so that what kills the
  # server's process group spares it.
  private def self.start : IO::FileDescriptor?
    process = Process.new("setsid", ["sh", "-c", SCRIPT, "poltergeist-reaper"], input: Process::Redirect::Pipe,
      output: Process::Redirect::Close, error: Process::Redirect::Close, chdir: "/")
    spawn { process.wait }
    process.input
  rescue IO::Error
    # without setsid a crash leaves things behind, as it did before
    nil
  end
end
