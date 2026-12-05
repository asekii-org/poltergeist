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
  @bus : DBus
  @kwin : KWin
  @live : Poltergeist::Live
  @app_id = ""
  getter client : Rect = Rect.new(0, 0, 0, 0)
  @handle = ""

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
      Poltergeist::Live.new
    rescue ex : Poltergeist::Error
      @bus.close
      raise Error.new(ex.message)
    end
    @kwin.watch
    calibrate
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
    remember(@kwin.place(@app_id, test.x, test.y))
  end

  def focus : Nil
    unless @kwin.window(@app_id).try(&.active)
      @kwin.activate(@app_id)
      sleep 100.milliseconds
      raise Error.new("the window did not get the keyboard focus") unless @kwin.window(@app_id).try(&.active)
    end
    # `#key` goes by the watch's reports, which may lag the activation
    deadline = Time.instant + 500.milliseconds
    until @kwin.active_class == @app_id
      raise Error.new("KWin did not report the window's activation") if Time.instant >= deadline
      sleep 10.milliseconds
    end
  end

  def shot : Image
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

  # Raises before a press when another program's window has the focus,
  # so no key reaches it; `#finish` releases what is held.
  def key(code : UInt16, down : Bool) : Nil
    key = Poltergeist::Key.new(code)
    if down
      active = @kwin.active_class
      unless active == @app_id
        raise Error.new("the window lost the keyboard focus to #{active.empty? ? "no window" : active}")
      end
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
