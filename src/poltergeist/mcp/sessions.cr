require "file_utils"
require "./desktops/*"
require "./program"
require "./shots"

# :nodoc:
# One open desktop with the programs started on it.
class Poltergeist::MCP::Session
  getter id : String
  getter desktop : Desktop
  getter input : Harness::Input
  getter programs = [] of Program

  def initialize(@id : String, @desktop : Desktop, @dir : String)
    @input = Harness::Input.new(@desktop)
    Dir.mkdir_p(@dir)
  end

  # Starts *command* on the desktop, with *env* on top of its environment.
  def launch(command : Array(String), env : Hash(String, String), chdir : String?) : Program
    merged = @desktop.env
    env.each { |key, value| merged[key] = value }
    Program.new(command, merged, chdir, File.join(@dir, "#{@programs.size + 1}.log")).tap { |program| @programs << program }
  end

  def program(pid : Int32) : Program
    @programs.find { |program| program.pid == pid } ||
      raise Failure.new("session #{id} started no program #{pid}; it has #{@programs.map(&.pid).join(", ").presence || "none"}")
  end

  # Returns the window *name* names: by id, app id or part of the title.
  def window?(name : String) : View?
    windows = @desktop.windows
    found = windows.select { |window| window.id == name }
    found = windows.select { |window| window.app_id == name } if found.empty?
    found = windows.select(&.title.downcase.includes?(name.downcase)) if found.empty?
    return found.first? if found.size < 2
    raise Failure.new("#{name.inspect} fits several windows; use an id:\n#{found.join('\n', &.describe)}")
  end

  # :ditto:
  def window(name : String) : View
    window?(name) || raise Failure.new(
      "no window #{name.inspect}; there are:\n#{@desktop.windows.join('\n', &.describe).presence || "none"}")
  end

  def close : Nil
    @input.release_all
    Program.stop(@programs)
  ensure
    @desktop.close
    FileUtils.rm_rf(@dir)
  end
end

# :nodoc:
# The open sessions and the screenshots taken of them.
class Poltergeist::MCP::Sessions
  getter shots = Shots.new
  getter all = [] of Session

  @count = 0
  @dir : String = File.tempname("poltergeist-mcp")
  # True from a stop by the user until the agent may go on.
  @stopped = false

  def open_nested(*args) : Session
    add("nested", Desktops::Nested.new(*args))
  end

  # Opens the running desktop; after the user stopped a live session only
  # with *resume*.
  def open_live(resume : Bool) : Session
    if live = @all.find(&.desktop.is_a?(Desktops::Live))
      raise Failure.new("session #{live.id} already has the live desktop") unless stopped?(live)
      close(live)
    end
    if @stopped && !resume
      raise Failure.new("the user stopped the live session with Escape; ask them, then pass resume: true")
    end
    add("live", Desktops::Live.new).tap { @stopped = false }
  end

  # Returns the session *id*, the only open one when nil.
  def get(id : String?) : Session
    if id
      return @all.find(&.id.== id) || raise Failure.new("no session #{id}; open: #{ids}")
    end
    case @all.size
    when 0 then raise Failure.new("no session is open; call session_open")
    when 1 then @all.first
    else        raise Failure.new("several sessions are open, name one: #{ids}")
    end
  end

  def close(session : Session) : Nil
    @stopped = true if stopped?(session)
    @all.delete(session)
    @shots.forget(session.id)
    session.close
  end

  # Closes every session.
  def close : Nil
    @all.dup.each do |session|
      close(session)
    rescue ex
      STDERR.puts "closing #{session.id}: #{ex.message}"
    end
    FileUtils.rm_rf(@dir)
  end

  private def add(kind : String, desktop : Desktop) : Session
    @count += 1
    id = "#{kind}-#{@count}"
    Session.new(id, desktop, File.join(@dir, id)).tap { |session| @all << session }
  end

  private def stopped?(session : Session) : Bool
    desktop = session.desktop
    desktop.is_a?(Desktops::Live) && desktop.stopped?
  end

  private def ids : String
    @all.map(&.id).join(", ").presence || "none"
  end
end
