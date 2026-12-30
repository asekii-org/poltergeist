require "../accessibility_bus"
require "../bus"
require "../desktop"

# :nodoc:
# A nested sway session, apart from the user's desktop: its own windows,
# input devices, clipboard and D-Bus session bus.
class Poltergeist::MCP::Desktops::Nested < Poltergeist::MCP::Desktop
  getter keymap : Harness::Keymap

  @bus : Bus
  # Started with the first program; the reason when there is none.
  @accessibility : (AccessibilityBus | Failure)?
  # When something was last done to the session.
  @touched = Time.instant

  def initialize(width : Int32, height : Int32, layout : String, variant : String, visible : Bool, cursor : Bool,
                 accessibility : Bool = true)
    @accessibility = Failure.new("this session was opened with accessibility off; open one with accessibility: true") unless accessibility
    @keymap = Nested.keymap(layout, variant)
    @layout = {layout, variant}
    @nested = Poltergeist::Nested.new(width, height, layout: layout, variant: variant, visible: visible, cursor: cursor)
    @bus = begin
      Reaper.process(@nested.pid)
      Reaper.folder(@nested.dir)
      # follow changes from here on, so that a later look need not wait
      @nested.changed_at
      Bus.new(Nested.env(@nested))
    rescue ex
      @nested.close
      raise ex
    end
  end

  # pc105 is the model the session's virtual keyboard has.
  protected def self.keymap(layout : String, variant : String) : Harness::Keymap
    Harness::Keymap.new(layout, variant.presence, "pc105", nil, 0)
  end

  protected def self.env(nested : Poltergeist::Nested) : Hash(String, String?)
    env = {"DISPLAY" => nil, "XDG_SESSION_TYPE" => "wayland", "XDG_CURRENT_DESKTOP" => "sway"} of String => String?
    nested.env.each { |key, value| env[key] = value }
    env
  end

  def env : Hash(String, String?)
    env = Nested.env(@nested).merge({"DBUS_SESSION_BUS_ADDRESS" => @bus.address} of String => String?)
    case found = @accessibility ||= accessibility_bus(env)
    in AccessibilityBus then env.merge(found.env)
    in Failure          then env
    end
  end

  # Starts the accessibility bus; programs also run without one.
  private def accessibility_bus(env : Hash(String, String?)) : AccessibilityBus | Failure
    AccessibilityBus.new(env, ->(_view : View) { @nested.scale })
  rescue ex : Failure | Harness::DBus::Error
    ex.as?(Failure) || Failure.new(ex.message)
  end

  def accessibility : Accessibility
    case found = @accessibility
    in AccessibilityBus then found.reader
    in Failure          then raise Failure.new(found.message)
    in Nil              then raise Failure.new("no program was started here")
    end
  end

  def area : Harness::Rect
    Harness::Rect.new(0, 0, @nested.width, @nested.height)
  end

  def describe : String
    layout, variant = @layout
    "nested, #{@nested.width}x#{@nested.height} at scale #{@nested.scale}, " \
    "layout #{layout}#{" #{variant}" unless variant.empty?}, WAYLAND_DISPLAY=#{@nested.display}"
  end

  def settings : Hash(String, JSON::Any)
    layout, variant = @layout
    found = {
      "width"  => JSON::Any.new(@nested.output_width.to_i64),
      "height" => JSON::Any.new(@nested.output_height.to_i64),
      "layout" => JSON::Any.new(layout),
    }
    found["variant"] = JSON::Any.new(variant) unless variant.empty?
    found["scale"] = JSON::Any.new(@nested.scale) unless @nested.scale == 1
    found["accessibility"] = JSON::Any.new(false) if @accessibility.is_a?(Failure)
    found
  end

  def changed_at : Time::Instant?
    @nested.changed_at.try { |changed| Math.max(changed, @touched) }
  end

  def touch : Nil
    @touched = Time.instant
  end

  def nested(feature : String) : Poltergeist::Nested
    touch
    @nested
  end

  # Switches the keyboard to the xkb *layout* and *variant*.
  def layout(layout : String, variant : String) : Nil
    keymap = Nested.keymap(layout, variant)
    @nested.layout(layout, variant)
    @keymap = keymap
    @layout = {layout, variant}
  end

  def windows : Array(View)
    @nested.windows.map do |window|
      View.new(window.id.to_s, window.app_id || "", window.title || "", window.pid.to_i64,
        Harness::Rect.new(window.x, window.y, window.width, window.height), window.focused?,
        window.fullscreen? ? "fullscreen" : "normal")
    end
  end

  def focus(view : View) : Nil
    command(view, "focus")
  end

  def check_keys(view : View?) : Nil
    raise Failure.new("no window has the keyboard focus") unless windows.any?(&.focused)
  end

  def close_window(view : View) : Nil
    command(view, "kill")
  end

  def place(view : View, x : Int32, y : Int32, width : Int32, height : Int32) : Nil
    command(view, "floating enable, resize set width #{width} px height #{height} px, move absolute position #{x} #{y}")
  end

  def state(view : View, state : String) : Nil
    case state
    when "fullscreen" then command(view, "fullscreen enable")
    when "normal"     then command(view, "fullscreen disable")
    else                   raise Failure.new("sway windows are only normal or fullscreen")
    end
  end

  def shot(area : Harness::Rect) : Harness::Image
    shot = @nested.screenshot
    image = Harness::Image.new(shot.width, shot.height, shot.pixels)
    return image if area == self.area
    scale = @nested.scale
    image.crop(Harness::Rect.new((area.x * scale).round.to_i, (area.y * scale).round.to_i,
      (area.width * scale).round.to_i, (area.height * scale).round.to_i))
  end

  def shot(view : View) : {Harness::Image, Harness::Rect}
    area = clip(view.area)
    {shot(area), area}
  end

  # Each key waits for sway to take it, which paces typing enough.
  def typing_delay : Time::Span
    Time::Span.zero
  end

  def key(code : UInt16, down : Bool) : Nil
    touch
    key = Key.new(code)
    down ? @nested.keyboard.press(key) : @nested.keyboard.release(key)
  end

  def move(x : Int32, y : Int32) : Nil
    touch
    @nested.pointer.move_to(x, y)
  end

  def button(code : UInt16, down : Bool) : Nil
    touch
    button = Button.new(code)
    down ? @nested.pointer.press(button) : @nested.pointer.release(button)
  end

  def scroll(dy : Int32, dx : Int32) : Nil
    touch
    @nested.pointer.wheel(dy, dx)
  end

  def touch_scroll(dy : Float64, dx : Float64) : Nil
    touch
    @nested.pointer.scroll(dy, dx)
  end

  def touch_lift : Nil
    touch
    @nested.pointer.scroll_end
  end

  def clipboard(primary : Bool) : Clipboard
    primary ? @nested.primary_selection : @nested.clipboard
  end

  def close : Nil
    @nested.close
  ensure
    close_buses
  end

  def abandon : Nil
    @nested.abandon
  ensure
    close_buses
  end

  private def close_buses : Nil
    @accessibility.as?(AccessibilityBus).try(&.close)
  ensure
    @bus.close
  end

  private def command(view : View, command : String) : Nil
    touch
    @nested.command("[con_id=#{view.id}] #{command}")
  end
end
