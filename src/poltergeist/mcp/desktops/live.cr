require "../desktop"
require "../../harness/screen_lock"

# :nodoc:
# The user's KDE Plasma session: KWin lists and places windows and takes
# the screenshots, input goes through kernel devices as from real hardware.
#
# Every key press first makes sure the window the agent named, or a dialog
# of it, has the keyboard focus, and every button press that the pointer is
# where it was sent: neither reaches a place the agent did not mean. Nothing
# is sent while the screen is locked, as it would go to the lock screen.
class Poltergeist::MCP::Desktops::Live < Poltergeist::MCP::Desktop
  getter keymap : Harness::Keymap

  @bus : Harness::DBus
  @kwin : Harness::KWin
  @live : Poltergeist::Live
  @lock : Harness::ScreenLock
  @accessibility : Accessibility?
  # The window keys may go to and its dialogs that had the focus.
  @target : View?
  @accepted = Set(String).new
  # Where the pointer was sent last.
  @pointed : {Int32, Int32}?

  def initialize
    @bus = Live.bus
    @kwin = begin
      Harness::KWin.new(@bus)
    rescue ex
      @bus.close
      raise ex
    end
    @lock, @keymap, @live = begin
      lock = Harness::ScreenLock.new(@bus)
      @kwin.on_signal { |signal| lock.take(signal) }
      @kwin.watch
      {lock, Harness::Keymap.kde(Live.group(@bus)), Poltergeist::Live.new}
    rescue ex
      @kwin.cleanup
      @bus.close
      raise ex
    end
  end

  # Connects to the session bus; raises unless KWin is on it.
  protected def self.bus : Harness::DBus
    bus = Harness::DBus.session
    begin
      bus.call("org.kde.KWin", "/Scripting", "org.freedesktop.DBus.Peer", "Ping")
    rescue ex
      bus.close
      raise ex
    end
    bus
  rescue ex : Harness::DBus::Error | IO::Error
    raise Failure.new("live sessions need KDE Plasma 6 on Wayland: #{ex.message}")
  end

  # Returns the index of the keyboard layout in use.
  protected def self.group(bus : Harness::DBus) : Int32
    layout = bus.call("org.kde.keyboard", "/Layouts", "org.kde.KeyboardLayouts", "getLayout").body.first?
    layout.as?(UInt32).try(&.to_i32) || 0
  rescue Harness::DBus::Error
    0
  end

  # Returns whether the user pressed the stop key.
  def stopped? : Bool
    @live.stopped?
  end

  def env : Hash(String, String?)
    {} of String => String?
  end

  def area : Harness::Rect
    Harness::Rect.new(@live.x, @live.y, @live.width, @live.height)
  end

  def describe : String
    screens = @live.screens.join(", ") { |s| "#{s.name} #{s.width}x#{s.height} at #{s.x},#{s.y}" }
    "live, screens: #{screens}#{"; stopped by the user with Escape" if stopped?}"
  end

  def settings : Hash(String, JSON::Any)
    {"mode" => JSON::Any.new("live")}
  end

  def live(feature : String) : Poltergeist::Live
    check_unlocked
    @live
  end

  def warnings : Array(String)
    return [] of String if stopped?
    @live.grabbed.map do |name|
      "another program holds #{name} and passes its input on, maybe to another machine; check the screenshot that it arrived"
    end
  end

  def windows : Array(View)
    @kwin.windows.map do |window|
      View.new(window.id, window.app_id, window.caption, window.pid, window.client, window.active, window.state)
    end
  end

  def focus(view : View) : Nil
    check_unlocked
    deadline = Time.instant + 1.second
    @kwin.on_window(view.id, "w.minimized = false; workspace.activeWindow = w;")
    # a dialog of the window may keep the focus
    until accepts?(view, @kwin.active_id)
      raise Failure.new("the window did not get the keyboard focus; #{holder} has it") if Time.instant >= deadline
      sleep 20.milliseconds
    end
    @target = view
  end

  def check_keys(view : View?) : Nil
    return if view
    raise Failure.new("name the window: on the live desktop keys would go to whatever the user has focused")
  end

  def check_input : Nil
    raise Failure.new("the user stopped the session with Escape") if stopped?
    check_unlocked
  end

  def close_window(view : View) : Nil
    @kwin.on_window(view.id, "w.closeWindow();")
  end

  def place(view : View, x : Int32, y : Int32, width : Int32, height : Int32) : Nil
    @kwin.on_window(view.id, <<-JS)
      w.fullScreen = false;
      w.setMaximize(false, false);
      var f = w.frameGeometry, c = w.clientGeometry;
      w.frameGeometry = {x: #{x} - (c.x - f.x), y: #{y} - (c.y - f.y),
                         width: #{width} + (f.width - c.width), height: #{height} + (f.height - c.height)};
      JS
  end

  def state(view : View, state : String) : Nil
    @kwin.on_window(view.id, <<-JS)
      w.minimized = #{state == "minimized"};
      w.fullScreen = #{state == "fullscreen"};
      if (#{state == "maximized"}) w.setMaximize(true, true);
      else if (#{state == "normal"}) w.setMaximize(false, false);
      JS
  end

  def shot(area : Harness::Rect) : Harness::Image
    Harness::Screenshot.area(@bus, area)
  rescue ex : Harness::Screenshot::Error
    raise Failure.new(refusal(ex))
  end

  def shot(view : View) : {Harness::Image, Harness::Rect}
    popups = @kwin.popups(view.id).map { |popup| {popup.id, popup.buffer} }
    {Harness::Screenshot.window(@bus, view.id, view.area, popups), view.area}
  rescue ex : Harness::Screenshot::Error
    raise Failure.new(refusal(ex))
  end

  def key(code : UInt16, down : Bool) : Nil
    key = Key.new(code)
    return @live.keyboard.release(key) unless down
    target = @target || raise Failure.new("no window was named for keys")
    # reading the active window also takes the signals of the lock, which
    # `#focus` asked for before the first key
    active = @kwin.active_id
    refuse_locked if @lock.locked?
    unless accepts?(target, active)
      raise Failure.new("stopped typing: #{holder} took the keyboard focus from #{target.title.inspect}")
    end
    @live.keyboard.press(key)
  end

  def move(x : Int32, y : Int32) : Nil
    # the kernel drops a position equal to the device's last one, though
    # the user may have moved the pointer since
    @live.pointer.move_to(x + 1.5, y + 0.5) if @pointed == {x, y}
    @live.pointer.move_to(x + 0.5, y + 0.5)
    @pointed = {x, y}
  end

  def button(code : UInt16, down : Bool) : Nil
    button = Button.new(code)
    return @live.pointer.release(button) unless down
    check_pointer
    @live.pointer.press(button)
  end

  def scroll(dy : Int32, dx : Int32) : Nil
    check_pointer
    @live.pointer.wheel(dy, dx)
  end

  def touch_scroll(dy : Float64, dx : Float64) : Nil
    check_pointer
    @live.pointer.scroll(dy, dx)
  end

  def touch_lift : Nil
    @live.pointer.scroll_end
  end

  def clipboard(primary : Bool) : Clipboard
    primary ? @live.primary_selection : @live.clipboard
  end

  # Reads what the user's programs report already: turning reports on would
  # change the user's settings.
  def accessibility : Accessibility
    @accessibility ||= begin
      reply = @bus.call("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress")
      Accessibility.new(reply.body.first?.as?(String) || "", ->(view : View) { @kwin.scale(view.id) })
    rescue ex : Harness::DBus::Error
      raise Failure.new("the desktop has no accessibility bus: #{ex.message}")
    end
  end

  def close : Nil
    @accessibility.try(&.close)
    @live.close
    @kwin.cleanup
  ensure
    @bus.close
  end

  private def refusal(error : Exception) : String
    "KWin gave no screenshot; run `#{Process.executable_path} setup` once to allow them (#{error.message})"
  end

  # Returns whether the window with id *active* is *view* or a dialog of it.
  private def accepts?(view : View, active : String) : Bool
    return true if active == view.id
    return false if active.empty?
    @accepted.clear unless @target.try(&.id) == view.id
    return true if @accepted.includes?(active)
    return false unless @kwin.within?(active, view.id)
    @accepted << active
    true
  rescue Harness::KWin::Error
    # the active window closed in between
    false
  end

  private def holder : String
    window = @kwin.active_window || return "no window"
    "#{window.app_id.presence || "a window"} #{window.caption.inspect}"
  end

  # Raises while the screen is locked.
  private def check_unlocked : Nil
    refuse_locked if @lock.refresh
  end

  private def refuse_locked : NoReturn
    raise Failure.new("the screen is locked; only the user can unlock it")
  end

  # Raises when another window would take a click meant for `#aimed`.
  private def check_uncovered(x : Int32, y : Int32) : Nil
    aimed = self.aimed || return
    cover = @kwin.cover(aimed.id, x, y) || return
    name = cover.app_id.presence || "another window"
    raise Failure.new("#{name} #{cover.caption.inspect} covers #{aimed.title.inspect} at #{x},#{y}; " \
                      "move it away, or leave out window to use what is on top")
  rescue Harness::KWin::Error
    raise Failure.new("cannot tell which window is at #{x},#{y}")
  end

  # Waits until the cursor is where the pointer was sent.
  private def check_pointer : Nil
    check_unlocked
    x, y = @pointed || raise Failure.new("give x and y first: the pointer is wherever the user left it")
    deadline = Time.instant + 500.milliseconds
    loop do
      cx, cy = @kwin.cursor
      return check_uncovered(x, y) if (cx - x).abs <= 1 && (cy - y).abs <= 1
      if Time.instant >= deadline
        raise Failure.new("the pointer is at #{cx},#{cy} instead of #{x},#{y}: the user moved it, or another program holds the device")
      end
      sleep 20.milliseconds
    end
  end
end
