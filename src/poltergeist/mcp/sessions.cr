require "file_utils"
require "./desktops/*"
require "./program"
require "./recorder"
require "./settings"
require "./shots"
require "./viewer"

# :nodoc:
# One open desktop with the programs started on it.
class Poltergeist::MCP::Session
  getter id : String
  getter desktop : Desktop
  getter input : Harness::Input
  getter programs = [] of Program
  # The picture the agent saw last.
  property seen : Harness::Image?
  # Set while what is done here is recorded.
  property recorder : Recorder?

  # Held while the desktop is looked at or closed beside the tool calls.
  @lock = Mutex.new
  @closed = false

  def initialize(@id : String, @desktop : Desktop, @dir : String)
    @input = Harness::Input.new(@desktop)
    @input.typing_delay = @desktop.typing_delay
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

  # Returns the windows *name* fits: by id, app id or part of the title.
  def fitting(name : String) : Array(View)
    windows = @desktop.windows
    found = windows.select { |window| window.id == name }
    found = windows.select { |window| window.app_id == name } if found.empty?
    found = windows.select(&.title.downcase.includes?(name.downcase)) if found.empty?
    found
  end

  # Returns the window *name* names: by id, app id or part of the title.
  def window?(name : String) : View?
    found = fitting(name)
    return found.first? if found.size < 2
    raise Failure.new("#{name.inspect} fits several windows; use an id:\n#{found.join('\n', &.describe)}")
  end

  # :ditto:
  def window(name : String) : View
    window?(name) || raise Failure.new(
      "no window #{name.inspect}; there are:\n#{@desktop.windows.join('\n', &.describe).presence || "none"}")
  end

  # Returns the window *name* names, or the focused one when nil.
  def window_or_focused(name : String?) : View
    return window(name) if name
    @desktop.windows.find(&.focused) || raise Failure.new("no window has the focus; name one")
  end

  # Yields the desktop to a look from outside the tool calls, which cannot
  # close the session meanwhile; returns nil once it is closed.
  def peek(& : Desktop -> T) : T? forall T
    @lock.synchronize { yield @desktop unless @closed }
  end

  def close : Nil
    @input.release_all
    Program.stop(@programs)
  ensure
    @lock.synchronize do
      @closed = true
      @desktop.close
    end
    FileUtils.rm_rf(@dir)
  end

  # Closes the session without giving its programs time to end.
  def abandon : Nil
    @closed = true
    @programs.each(&.kill)
    @desktop.abandon
  ensure
    FileUtils.rm_rf(@dir)
  end
end

# :nodoc:
# The open sessions and the screenshots taken of them.
class Poltergeist::MCP::Sessions
  getter shots = Shots.new
  getter all = [] of Session

  @count = 0
  # The directory of everything the sessions write.
  getter dir : String = File.tempname("poltergeist-mcp")
  @viewer : Viewer?

  # *close* runs the tool `session_close` for an id, in turn with the other
  # calls.
  def initialize(@close : String -> String)
  end

  # True from a stop by the user until the agent may go on.
  @stopped = false
  @abandoned = false

  def open_nested(*args) : Session
    add("nested", Desktops::Nested.new(*args))
  end

  # Opens the running desktop; after the user stopped a live session only
  # with *resume*.
  def open_live(resume : Bool) : Session
    raise Failure.new("the user turned live sessions off in the settings") unless Settings.live?
    if live = @all.find(&.desktop.is_a?(Desktops::Live))
      raise Failure.new("session #{live.id} already has the live desktop") unless stopped?(live)
      close(live)
    end
    if @stopped && !resume
      raise Failure.new("the user stopped the live session with Escape; ask them, then pass resume: true")
    end
    add("live", Desktops::Live.new).tap { @stopped = false }
  end

  # Returns the stream for the client's interface, opened on first use.
  def viewer : Viewer
    @viewer ||= begin
      make_dir
      Viewer.new(self, Settings.socket || File.join(@dir, "view.sock"), @close)
    end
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

  # Closes every session at once, as the process ends; returns false when
  # that is already under way.
  def abandon : Bool
    return false if @abandoned
    @abandoned = true
    sessions = @all.dup
    @all.clear
    sessions.each do |session|
      session.abandon
    rescue ex
      STDERR.puts "closing #{session.id}: #{ex.message}"
    end
    @viewer.try(&.close)
    FileUtils.rm_rf(@dir)
    Reaper.done
    true
  end

  private def add(kind : String, desktop : Desktop) : Session
    @count += 1
    id = "#{kind}-#{@count}"
    make_dir
    Session.new(id, desktop, File.join(@dir, id)).tap { |session| @all << session }
  end

  # Other users may not read the logs or the pictures.
  private def make_dir : Nil
    return if Dir.exists?(@dir)
    Dir.mkdir_p(@dir, 0o700)
    Reaper.folder(@dir)
  end

  private def stopped?(session : Session) : Bool
    desktop = session.desktop
    desktop.is_a?(Desktops::Live) && desktop.stopped?
  end

  private def ids : String
    @all.map(&.id).join(", ").presence || "none"
  end
end
