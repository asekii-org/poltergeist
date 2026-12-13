require "../backend"
require "../dbus"
require "../kwin"
require "../screenshot"

# :nodoc:
# The user's KDE Plasma session: KWin places the window and takes the
# screenshots, input goes through poltergeist's virtual uinput devices, so
# it takes over the real keyboard and pointer. Pressing Escape on a real
# keyboard stops the run.
class Poltergeist::Harness::Backends::KDE < Poltergeist::Harness::Backend
  # How long a new keyboard waits for a program that grabs every
  # keyboard, such as an input sharing tool, to take it over.
  private GRAB_WAIT = 3.seconds

  @bus : DBus
  @kwin : KWin
  @live : Poltergeist::Live
  @app_id = ""
  getter client : Rect = Rect.new(0, 0, 0, 0)
  @handle = ""
  @unfocused = false

  def initialize
    @bus = DBus.session
    @kwin = KWin.new(@bus)
    group = begin
      @bus.call("org.kde.keyboard", "/Layouts", "org.kde.KeyboardLayouts", "getLayout").body.first?.as?(UInt32) || 0_u32
    rescue DBus::Error
      0_u32
    end
    super(Keymap.kde(group.to_i32))
    @live = begin
      Poltergeist::Live.new(grab_wait: GRAB_WAIT)
    rescue ex : Poltergeist::Error
      @bus.close
      raise Error.new(ex.message)
    end
    @kwin.watch
    calibrate
    # made now, so a program that grabs it does so before the first case
    @live.keyboard
  end

  def grabs_input? : Bool
    true
  end

  def stopped? : Bool
    @live.stopped?
  end

  def open(app : App, test : Case, timeout : Time::Span) : Nil
    @app_id = app.app_id
    @kwin.wait_window(@app_id, timeout)
    size = @kwin.window(@app_id).try(&.client)
    remember(@kwin.place(@app_id, test.x, test.y))
    keep_size(size.width, size.height) if size
    focus
  end

  # Dropping the decoration takes effect later and gives its room to the
  # client: resizes the client back until KWin reports *width* by *height*.
  private def keep_size(width : Int32, height : Int32) : Nil
    deadline = Time.instant + 2.seconds
    loop do
      sleep 50.milliseconds
      w = @kwin.window(@app_id) || break
      client = w.client
      if client.width == width && client.height == height && w.frame.height == height
        remember(w)
        break
      end
      raise Error.new("KWin did not keep the window at #{width}x#{height}") if Time.instant >= deadline
      remember(@kwin.resize(@app_id, width, height))
    end
  end

  def focus : Nil
    @unfocused = false
    # a helper window closing (such as the clipboard reader's) may hand
    # the focus to another window right after: activate until it sticks
    deadline = Time.instant + 1.second
    until @kwin.window(@app_id).try(&.active)
      if Time.instant >= deadline
        raise Error.new("the window did not get the keyboard focus; #{@kwin.active_class.presence || "no window"} has it")
      end
      @kwin.activate(@app_id)
      sleep 100.milliseconds
    end
    # `#key` goes by the watch's reports, which may lag the activation
    deadline = Time.instant + 500.milliseconds
    until @kwin.active_class == @app_id
      raise Error.new("KWin did not report the window's activation") if Time.instant >= deadline
      sleep 10.milliseconds
    end
  end

  # Takes the focus back first when another program's window has it: an
  # unfocused window draws its cursor hollow.
  def shot : Image
    sleep 200.milliseconds if reclaim_focus
    popups = @kwin.popups(@handle).map { |popup| {popup.id, popup.buffer} }
    Screenshot.window(@bus, @handle, @client, popups)
  end

  def resize(width : Int32, height : Int32) : Nil
    remember(@kwin.resize(@app_id, width, height))
  end

  def close_window : Nil
    @kwin.close(@app_id)
  end

  def title : String?
    @kwin.window(@app_id).try(&.caption)
  end

  def window_state : String?
    @kwin.window(@app_id).try(&.state)
  end

  # Activates the desktop, which `#shot` and presses leave active until
  # `#focus`.
  def unfocus : Nil
    @kwin.activate_desktop
    @unfocused = true
    deadline = Time.instant + 1.second
    while @kwin.active_class == @app_id
      raise Error.new("KWin kept the focus on the window") if Time.instant >= deadline
      sleep 10.milliseconds
    end
  end

  def free_focus : Nil
    @unfocused = true
  end

  def reserved : {Int32, Int32, Int32, Int32}
    @kwin.reserved
  end

  def attention? : Bool
    @kwin.window(@app_id).try(&.attention) || false
  end

  # Takes the focus back before a press when another program's window has
  # it, so no key reaches that program; `#finish` releases what is held.
  def key(code : UInt16, down : Bool) : Nil
    key = Poltergeist::Key.new(code)
    if down
      reclaim_focus
      poltergeist { @live.keyboard.press(key) }
    else
      poltergeist { @live.keyboard.release(key) } unless stopped?
    end
  end

  def move(x : Int32, y : Int32) : Nil
    move_pointer(@client.x + x, @client.y + y)
  end

  def button(code : UInt16, down : Bool) : Nil
    button = Poltergeist::Button.new(code)
    if down
      poltergeist { @live.pointer.press(button) }
    else
      poltergeist { @live.pointer.release(button) } unless stopped?
    end
  end

  def scroll(dy : Int32, dx : Int32) : Nil
    poltergeist { @live.pointer.wheel(dy, dx) }
  end

  def touch_scroll(dy : Float64, dx : Float64) : Nil
    poltergeist { @live.pointer.scroll(dy, dx) }
  end

  def touch_lift : Nil
    poltergeist { @live.pointer.scroll_end }
  end

  def clipboard : String
    poltergeist { @live.clipboard.text } || ""
  end

  def copy(text : String) : Nil
    poltergeist { @live.clipboard.text = text }
  end

  def finish(app : App) : Nil
    release_all
    @kwin.close(@app_id) unless app.exited?
  end

  def close : Nil
    release_all
    @live.close
    @kwin.cleanup
    @bus.close
  end

  private def release_all : Nil
    @live.keyboard.release_all
    @live.pointer.release_all
  rescue Poltergeist::Stopped
  end

  private def remember(w : KWin::Window) : Nil
    @client = w.client
    @handle = w.id
  end

  # Runs the block, turning poltergeist's errors into `Error`; a stop by
  # the user goes through as `Poltergeist::Stopped`.
  private def poltergeist(&)
    yield
  rescue ex : Poltergeist::Stopped
    raise ex
  rescue ex : Poltergeist::Error
    raise Error.new(ex.message)
  end

  # Activates the window again when a window of another program took the
  # focus, such as the one `wl-paste` opens for a moment on each clipboard
  # change where KWin denies it the data-control protocol; returns whether
  # it did. Raises when a window of the program under test has the focus,
  # or none does.
  private def reclaim_focus : Bool
    return false if @unfocused
    cls = @kwin.active_class
    return false if cls == @app_id
    active = @kwin.active_window
    own = @kwin.window(@app_id)
    if active.nil? || own.nil? || active.pid == own.pid
      raise Error.new("the window lost the keyboard focus to #{cls.presence || "no window"}")
    end
    STDERR.puts "note: took the focus back from #{cls.presence || "a window"} (pid #{active.pid})"
    focus
    true
  end

  # Aims at the middle of the pixel.
  private def move_pointer(x : Int32, y : Int32) : Nil
    poltergeist { @live.pointer.move_to(x + 0.5, y + 0.5) }
  end

  # Checks at three points that the pointer lands where KWin puts the
  # cursor, retried when the cursor was disturbed.
  private def calibrate : Nil
    desktop = @kwin.desktop
    points = { {desktop.x + desktop.width // 4, desktop.y + desktop.height // 4},
              {desktop.x + desktop.width * 3 // 4, desktop.y + desktop.height * 3 // 4},
              {desktop.x + desktop.width // 2, desktop.y + desktop.height // 2} }
    miss = nil
    3.times do
      miss = points.each do |(x, y)|
        got = probe(x, y)
        break {x, y, got} unless (got[0] - x).abs <= 1 && (got[1] - y).abs <= 1
      end
      return if miss.nil?
    end
    if m = miss
      raise Error.new("pointer calibration is off: wanted #{m[0]},#{m[1]}, got #{m[2][0]},#{m[2][1]}")
    end
  end

  # Moves to (*x*, *y*) and returns the cursor once it has moved and come
  # to rest.
  private def probe(x : Int32, y : Int32) : {Int32, Int32}
    before = @kwin.cursor
    # the kernel drops a value equal to the device's last one, so step off
    # the target first to make a retry move again
    move_pointer(x + 1, y + 1)
    move_pointer(x, y)
    last = before
    moved = false
    20.times do
      sleep 50.milliseconds
      now = @kwin.cursor
      moved ||= now != before
      return now if moved && now == last
      last = now
    end
    last
  end
end
