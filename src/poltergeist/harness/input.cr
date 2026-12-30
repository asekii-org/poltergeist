require "./device"

# :nodoc:
# Keyboard and pointer actions of the steps, built from a device's key and
# button events and its keymap. Keeps track of what is held down so a
# failure releases it.
class Poltergeist::Harness::Input
  class Error < Exception
  end

  # Pause between key and button events, so clients see them in order and
  # without coalescing.
  property delay : Time::Span = 8.milliseconds

  # The pause between the key events of `#type`, zero for a device that
  # returns once the compositor took each key.
  property typing_delay : Time::Span = 8.milliseconds

  @held_keys = Set(UInt16).new
  @held_buttons = Set(UInt16).new

  def initialize(@device : Device)
  end

  def keymap : Keymap
    @device.keymap
  end

  # Releases every key and button held down.
  def release_all : Nil
    @held_keys.each { |k| @device.key(k, false) rescue nil }
    @held_buttons.each { |b| @device.button(b, false) rescue nil }
    @held_keys.clear
    @held_buttons.clear
  end

  # Returns whether a key or button is held down.
  def held? : Bool
    !(@held_keys.empty? && @held_buttons.empty?)
  end

  # Returns the evdev code of *button* (`left`, `middle`, `right`, `back`,
  # `forward`).
  def self.button(name : String) : UInt16
    case name
    when "left"    then Device::BTN_LEFT
    when "middle"  then Device::BTN_MIDDLE
    when "right"   then Device::BTN_RIGHT
    when "back"    then Device::BTN_BACK
    when "forward" then Device::BTN_FORWARD
    else                raise Error.new("unknown button #{name}")
    end
  end

  # Moves the pointer to *x*, *y* in the client area.
  def move(x : Int32, y : Int32) : Nil
    @device.move(x, y)
    sleep @delay
  end

  def button_down(button : UInt16) : Nil
    @held_buttons << button
    @device.button(button, true)
    sleep @delay
  end

  def button_up(button : UInt16) : Nil
    @held_buttons.delete(button)
    @device.button(button, false)
    sleep @delay
  end

  def click(button : UInt16, count : Int32) : Nil
    count.times do
      button_down(button)
      button_up(button)
    end
  end

  # Presses *button* at *from*, moves to *to* in *steps* and releases it.
  def drag(from : {Int32, Int32}, to : {Int32, Int32}, button : UInt16, steps : Int32 = 12) : Nil
    move(*from)
    button_down(button)
    (1..steps).each do |i|
      move(from[0] + (to[0] - from[0]) * i // steps, from[1] + (to[1] - from[1]) * i // steps)
    end
    sleep 50.milliseconds
    button_up(button)
  end

  def scroll(dy : Int32, dx : Int32 = 0) : Nil
    @device.scroll(dy, dx)
    sleep @delay
  end

  # Scrolls *dy* pixels down and *dx* right with two fingers on a
  # touchpad, quickly, then lifts them, so programs see a flick.
  def swipe(dy : Int32, dx : Int32 = 0) : Nil
    steps = Math.max((Math.max(dy.abs, dx.abs) / SWIPE_STEP).ceil.to_i, 1)
    steps.times do
      @device.touch_scroll(dy / steps, dx / steps)
      sleep SWIPE_GAP
    end
    @device.touch_lift
    sleep @delay
  end

  # Pixels and time between the reports of a swipe: about 2.5 pixels a
  # millisecond.
  private SWIPE_STEP = 20
  private SWIPE_GAP  = 8.milliseconds

  # Types *text* with the layout's keys; raises for characters it lacks.
  def type(text : String) : Nil
    strokes = text.chars.map do |char|
      keymap.char(char) || raise Error.new("layout #{keymap.description} cannot type #{char.inspect}")
    end
    strokes.each { |keystroke| stroke(keystroke.code, keystroke.modifiers, @typing_delay) }
  end

  # Presses a combination like `ctrl+shift+c`, `alt+F4` or `Return`: the
  # modifiers named before the last `+` and the keysym after it.
  def combo(combo : String) : Nil
    parts = combo.split('+')
    parts = parts[0..-3] + ["+"] if combo.ends_with?("++")
    name = parts.pop
    mods = parts.map { |mod| keymap.modifier(mod) || raise Error.new("unknown modifier #{mod} in #{combo}") }
    stroke = (name.size == 1 ? keymap.char(name[0]) : nil) || keymap.named(name) ||
             raise Error.new("layout #{keymap.description} has no key #{name}")
    stroke(stroke.code, (mods + stroke.modifiers).uniq)
  end

  # Holds or releases the key of keysym *name* or modifier *name*.
  def key(name : String, down : Bool) : Nil
    code = keymap.modifier(name) || keymap.named(name).try(&.code) ||
           raise Error.new("layout #{keymap.description} has no key #{name}")
    down ? press(code) : release(code)
  end

  private def press(code : UInt16, delay : Time::Span = @delay) : Nil
    @held_keys << code
    @device.key(code, true)
    pause(delay)
  end

  private def release(code : UInt16, delay : Time::Span = @delay) : Nil
    @held_keys.delete(code)
    @device.key(code, false)
    pause(delay)
  end

  private def stroke(code : UInt16, modifiers : Array(UInt16), delay : Time::Span = @delay) : Nil
    modifiers.each { |modifier| press(modifier, delay) }
    press(code, delay)
    release(code, delay)
    modifiers.reverse_each { |modifier| release(modifier, delay) }
  end

  # Sleeps for *span*; other fibers get their turn even when it is zero.
  private def pause(span : Time::Span) : Nil
    span.positive? ? sleep(span) : Fiber.yield
  end
end
