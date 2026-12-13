require "../backend"

# :nodoc:
# A nested sway from poltergeist, started once per run: headless, or shown
# as a window of the user's Wayland session. Input goes through Wayland
# virtual devices, so the user's keyboard and pointer stay free; sway's IPC
# places the window and screencopy takes the screenshots, without the
# pointer.
class Poltergeist::Harness::Backends::Sway < Poltergeist::Harness::Backend
  WIDTH  = 1600
  HEIGHT = 1000

  private SETTINGS = [
    "mouse_warping none",
    "floating_maximum_size -1 x -1",
    "default_floating_border none",
    %(for_window [app_id="^poltergeist-"] floating enable),
    "focus_on_window_activation urgent",
  ]

  @nested : Poltergeist::Nested
  @app_id = ""
  @layout = {"us", ""}
  getter client : Rect = Rect.new(0, 0, 0, 0)

  # Starts sway; *show* puts it in a window of the current session.
  def initialize(show : Bool, timeout : Time::Span = 10.seconds)
    # the keymap of the nested sway's virtual keyboard (us, pc105): left
    # empty, xkbcommon would take the user's XKB_DEFAULT_* layout instead
    super(Keymap.new("us", nil, "pc105", nil, 0))
    raise Error.new("-S needs a Wayland session") if show && !ENV["WAYLAND_DISPLAY"]?.presence
    @nested = begin
      Poltergeist::Nested.new(WIDTH, HEIGHT, visible: show, timeout: timeout, cursor: false)
    rescue ex : Poltergeist::Error
      raise Error.new(ex.message)
    end
    SETTINGS.each { |setting| run(setting) }
  end

  def layout(layout : String?, variant : String?) : Nil
    wanted = {layout || "us", variant || ""}
    return if wanted == @layout
    @keymap = Keymap.new(wanted[0], wanted[1].presence, "pc105", nil, 0)
    begin
      poltergeist { @nested.layout(*wanted) }
    rescue ex : ArgumentError
      raise Error.new(ex.message)
    end
    @layout = wanted
  end

  def tool_env : Hash(String, String?)
    env = {"DISPLAY" => nil} of String => String?
    @nested.env.each { |key, value| env[key] = value }
    env
  end

  def open(app : App, test : Case, timeout : Time::Span) : Nil
    @app_id = app.app_id
    # park the pointer where no window opens, so none starts under it
    move_pointer(WIDTH - 1, HEIGHT - 1)
    deadline = Time.instant + timeout
    until window
      raise Error.new("the app exited before its window opened") if app.exited?
      raise Error.new("no window with app id #{@app_id} after #{timeout.total_seconds}s") if Time.instant >= deadline
      sleep 100.milliseconds
    end
    command("floating enable, move absolute position #{test.x} #{test.y}, focus")
    remember
  end

  def focus : Nil
    return if window.try(&.focused?)
    command("focus")
    sleep 50.milliseconds
  end

  def shot : Image
    shot = poltergeist { @nested.screenshot }
    Image.new(shot.width, shot.height, shot.pixels).crop(@client)
  end

  def resize(width : Int32, height : Int32) : Nil
    command("resize set width #{width} px height #{height} px")
    remember
  end

  def close_window : Nil
    command("kill")
  end

  def title : String?
    window.try(&.title)
  end

  # Shows an empty workspace: sway has no window without the focus but a
  # hidden one, so shots see none of the window until `#focus`, which
  # shows its workspace again.
  def unfocus : Nil
    run("workspace away")
  end

  def reserved : {Int32, Int32, Int32, Int32}
    poltergeist { @nested.reserved }
  end

  def attention? : Bool
    window.try(&.urgent?) || false
  end

  # sway neither maximizes nor minimizes floating windows.
  def window_state : String?
    window.try { |w| w.fullscreen? ? "fullscreen" : "normal" }
  end

  def key(code : UInt16, down : Bool) : Nil
    key = Poltergeist::Key.new(code)
    poltergeist { down ? @nested.keyboard.press(key) : @nested.keyboard.release(key) }
  end

  def move(x : Int32, y : Int32) : Nil
    move_pointer(@client.x + x, @client.y + y)
  end

  def button(code : UInt16, down : Bool) : Nil
    button = Poltergeist::Button.new(code)
    poltergeist { down ? @nested.pointer.press(button) : @nested.pointer.release(button) }
  end

  def scroll(dy : Int32, dx : Int32) : Nil
    poltergeist { @nested.pointer.wheel(dy, dx) }
  end

  def touch_scroll(dy : Float64, dx : Float64) : Nil
    poltergeist { @nested.pointer.scroll(dy, dx) }
  end

  def touch_lift : Nil
    poltergeist { @nested.pointer.scroll_end }
  end

  def preedit(text : String) : Nil
    poltergeist { @nested.input_method.preedit(text) }
  end

  def commit(text : String) : Nil
    poltergeist { @nested.input_method.commit(text) }
  end

  def clipboard : String
    poltergeist { @nested.clipboard.text } || ""
  end

  def copy(text : String) : Nil
    poltergeist { @nested.clipboard.text = text }
  end

  def finish(app : App) : Nil
    @nested.keyboard.release_all
    @nested.pointer.release_all
    command("kill") unless app.exited? || window.nil?
  rescue Error | Poltergeist::Error
  end

  def close : Nil
    @nested.close
  end

  private def move_pointer(x : Int32, y : Int32) : Nil
    poltergeist { @nested.pointer.move_to(x, y) }
  end

  private def window : Poltergeist::Window?
    poltergeist { @nested.windows.find { |each| each.app_id == @app_id } }
  end

  # Waits until the window's rectangle holds still, then keeps it.
  private def remember : Nil
    20.times do |attempt|
      window = self.window || raise Error.new("the window of #{@app_id} is gone")
      rect = Rect.new(window.x, window.y, window.width, window.height)
      stable = rect == @client && attempt > 0
      @client = rect
      break if stable
      sleep 30.milliseconds
    end
  end

  # Runs *command* on the app's window.
  private def command(command : String) : Nil
    run(%([app_id="^#{Regex.escape(@app_id)}$"] #{command}))
  end

  private def run(command : String) : Nil
    @nested.command(command)
  rescue ex : Poltergeist::Error
    raise Error.new("sway: #{command}: #{ex.message}")
  end

  private def poltergeist(&)
    yield
  rescue ex : Poltergeist::Error
    raise Error.new(ex.message)
  end
end
