module Poltergeist
  # A screen of the desktop, in logical pixels of the workspace.
  record Screen, name : String, x : Int32, y : Int32, width : Int32, height : Int32

  # Event codes from linux/input-event-codes.h.
  private module Codes
    REL_X             = 0x00_u16
    REL_Y             = 0x01_u16
    REL_HWHEEL        = 0x06_u16
    REL_WHEEL         = 0x08_u16
    REL_WHEEL_HI_RES  = 0x0b_u16
    REL_HWHEEL_HI_RES = 0x0c_u16

    ABS_X              = 0x00_u16
    ABS_Y              = 0x01_u16
    ABS_PRESSURE       = 0x18_u16
    ABS_TILT_X         = 0x1a_u16
    ABS_TILT_Y         = 0x1b_u16
    ABS_MT_SLOT        = 0x2f_u16
    ABS_MT_POSITION_X  = 0x35_u16
    ABS_MT_POSITION_Y  = 0x36_u16
    ABS_MT_TRACKING_ID = 0x39_u16

    BTN_LEFT           = 0x110_u16
    BTN_TOOL_PEN       = 0x140_u16
    BTN_TOOL_FINGER    = 0x145_u16
    BTN_TOUCH          = 0x14a_u16
    BTN_TOOL_DOUBLETAP = 0x14d_u16

    INPUT_PROP_POINTER   = 0x00_u16
    INPUT_PROP_DIRECT    = 0x01_u16
    INPUT_PROP_BUTTONPAD = 0x02_u16

    # Absolute axes span 0 to this, scaled over the target area.
    ABS_MAX = 65535
  end

  # A rectangle that absolute devices map onto, in logical pixels.
  private record Area, x : Float64, y : Float64, width : Float64, height : Float64 do
    # Returns the device units of (*x*, *y*), clamped to the axis range.
    def units(x : Float64, y : Float64) : {Int32, Int32}
      {scale(x - @x, @width), scale(y - @y, @height)}
    end

    private def scale(offset : Float64, size : Float64) : Int32
      (offset * (Codes::ABS_MAX + 1) / size).round.clamp(0, Codes::ABS_MAX).to_i32
    end
  end

  # Drives the real desktop of the running Wayland session through kernel
  # input devices: what it types and clicks reaches the focused window as if
  # a person did it.
  #
  # Needs write access to /dev/uinput, usually by membership of the
  # `input` group. Pressing the stop key (Escape by default) on a real
  # keyboard removes every device and makes further input raise `Stopped`.
  #
  # ```
  # Poltergeist::Live.open do |session|
  #   session.pointer.move_to(400, 300)
  #   session.pointer.click
  #   session.keyboard.type("hello")
  # end
  # ```
  class Live
    # Returns the screens of the desktop.
    getter screens : Array(Screen)
    @client : Client
    @keymap : Keymap
    @guard : Guard
    @watch : StopWatch?
    @keyboard : LiveKeyboard?
    @pointer : LivePointer?
    @touch : Touch?
    @tablet : Tablet?
    @agent : Agent?
    @data_control : (WlrDataControl | ExtDataControl)?
    @closed = false

    # Opens a session, yields it and closes it.
    def self.open(*args, **options, & : Live ->)
      session = new(*args, **options)
      begin
        yield session
      ensure
        session.close
      end
    end

    # Connects to the Wayland session *display*.
    #
    # Keys are typed with the compositor's keymap unless *layout* (and
    # *variant*) name another. *stop* is the key that stops the session, nil
    # for none. New devices wait *settle* for the compositor to open them;
    # each input waits *pace* so the compositor reads devices in order. A
    # new keyboard also waits up to *grab_wait* for a program that grabs
    # every keyboard, such as an input sharing tool, so no key goes astray
    # while that program takes it over.
    # Raises `Error` without a compositor or /dev/uinput access.
    def initialize(@display : String = ENV["WAYLAND_DISPLAY"]? || "wayland-0", *, layout : String? = nil,
                   variant : String = "", stop : Key? = Key::Escape,
                   @settle : Time::Span = 500.milliseconds, pace : Time::Span = 4.milliseconds,
                   @grab_wait : Time::Span = Time::Span.zero)
      unless File::Info.writable?("/dev/uinput")
        raise Error.new("cannot write /dev/uinput; the user needs to be in its group, usually input")
      end
      @client = client = Client.new(@display)
      @screens, @keymap = Live.describe(client, layout, variant)
      @guard = Guard.new(pace)
      if key = stop
        guard = @guard
        @watch = StopWatch.new(key) { guard.stop }
      end
    end

    # Returns the screens and the keymap of the session at *client*,
    # closing *client* when that fails.
    protected def self.describe(client : Client, layout : String?, variant : String) : {Array(Screen), Keymap}
      {screens(client), layout ? Keymap.new(layout, variant) : keymap(client)}
    rescue ex
      client.close
      raise ex
    end

    # What the compositor told about an output so far.
    private class Output
      property name : String
      property x = 0
      property y = 0
      property width = 0
      property height = 0

      def initialize(@name)
      end
    end

    # Returns the screens of the workspace.
    protected def self.screens(client : Client) : Array(Screen)
      manager = client.bind(Wayland::Protocol::ZxdgOutputManagerV1) if client.has?(Wayland::Protocol::ZxdgOutputManagerV1)
      outputs = [] of Output
      proxies = client.bind_all(Wayland::Protocol::WlOutput) do |index, event|
        output = outputs[index]
        case event
        when Wayland::Protocol::WlOutput::Event::Mode
          output.width, output.height = event.width, event.height if manager.nil? && event.flags.raw & 1 != 0
        when Wayland::Protocol::WlOutput::Event::Name
          output.name = event.name
        end
      end
      proxies.each_with_index do |proxy, index|
        outputs << (output = Output.new("output-#{index}"))
        manager.try &.get_xdg_output(proxy, client.queue) do |_, _, event|
          case event
          when Wayland::Protocol::ZxdgOutputV1::Event::LogicalPosition then output.x, output.y = event.x, event.y
          when Wayland::Protocol::ZxdgOutputV1::Event::LogicalSize     then output.width, output.height = event.width, event.height
          end
        end
      end
      client.roundtrip
      client.roundtrip
      screens = outputs.map { |output| Screen.new(output.name, output.x, output.y, output.width, output.height) }
      raise Error.new("the compositor shows no screens") if screens.empty?
      screens
    end

    # Returns the keymap the compositor gives keyboards of its seat.
    protected def self.keymap(client : Client) : Keymap
      text = nil
      keyboard = client.bind(Wayland::Protocol::WlSeat).get_keyboard(client.queue) do |_, _, event|
        next unless event.is_a?(Wayland::Protocol::WlKeyboard::Event::Keymap)
        size = event.size
        if event.format.raw == 1
          data = LibC.mmap(nil, size, LibC::PROT_READ, LibC::MAP_PRIVATE, event.fd.fd, 0)
          unless data == LibC::MAP_FAILED
            text = String.new(data.as(UInt8*), size).rstrip('\0')
            LibC.munmap(data, size)
          end
        end
        event.fd.close
      end
      client.roundtrip
      client.roundtrip
      keyboard.release
      received = text
      raise Error.new("the compositor sent no keymap; pass layout:") unless received
      Keymap.new(received)
    end

    # Returns the left edge of the workspace.
    def x : Int32
      @screens.min_of(&.x)
    end

    # Returns the top edge of the workspace.
    def y : Int32
      @screens.min_of(&.y)
    end

    # Returns the workspace width in logical pixels.
    def width : Int32
      @screens.max_of { |screen| screen.x + screen.width } - x
    end

    # Returns the workspace height in logical pixels.
    def height : Int32
      @screens.max_of { |screen| screen.y + screen.height } - y
    end

    # Returns the keyboard, made on first use.
    def keyboard : Keyboard
      @keyboard ||= LiveKeyboard.new(@guard, @keymap, @settle, @grab_wait)
    end

    # Returns the mouse, made on first use; it points over the whole
    # workspace.
    def pointer : Pointer
      @pointer ||= LivePointer.new(@guard, workspace, @settle)
    end

    # Returns the touchscreen, made on first use.
    def touch : Touch
      @touch ||= Touch.new(@guard, workspace, @settle)
    end

    # Returns the pen tablet, made on first use.
    def tablet : Tablet
      @tablet ||= Tablet.new(@guard, workspace, @settle)
    end

    # Returns the clipboard of the seat.
    #
    # Raises `Error` when the compositor lacks a data-control protocol.
    def clipboard : Clipboard
      Clipboard.new(data_control, false)
    end

    # Returns the primary selection, which middle-click pastes.
    def primary_selection : Clipboard
      Clipboard.new(data_control, true)
    end

    # Returns true after the stop key was pressed.
    def stopped? : Bool
      @guard.stopped?
    end

    # Returns the names of the session's devices that another program holds
    # grabbed: their input goes where that program sends it.
    def grabbed : Array(String)
      @guard.grabbed
    end

    def closed? : Bool
      @closed
    end

    # Releases held keys, buttons, fingers and the pen and removes the
    # devices.
    def close : Nil
      return if @closed
      @closed = true
      {@keyboard, @pointer, @touch, @tablet}.each do |device|
        device.try &.release_all
      rescue Error
      end
      @watch.try &.close
      @guard.stop
      @agent.try &.close
      @client.close
    end

    private def workspace : Area
      Area.new(x.to_f, y.to_f, width.to_f, height.to_f)
    end

    private def data_control : WlrDataControl | ExtDataControl
      @data_control ||= begin
        agent = @agent ||= Agent.new(@display)
        if agent.client.has?(Wayland::Protocol::ExtDataControlManagerV1)
          ExtDataControl.new(agent)
        else
          WlrDataControl.new(agent)
        end
      end
    end
  end

  # A keyboard made through uinput.
  private class LiveKeyboard < Keyboard
    @device : Uinput

    def initialize(@guard : Guard, keymap : Keymap, settle : Time::Span, grab_wait : Time::Span)
      super(keymap)
      @device = @guard.device(settle, "#{StopWatch::PREFIX} keyboard #{Process.pid}",
        keys: Key.values.map(&.value))
      @guard.await_grab(@device, grab_wait) if grab_wait > Time::Span.zero
    end

    protected def send_key(key : Key, pressed : Bool) : Nil
      @guard.emit(@device, { {LibSys::EV_KEY, key.value, pressed ? 1 : 0} })
    end
  end

  # A mouse made through uinput: an absolute device for positions, buttons
  # and the wheel, and a relative one, made on first use, for motion.
  private class LivePointer < Pointer
    @device : Uinput
    @relative : Uinput?
    @touchpad : Uinput?
    @remainder = {0.0, 0.0}
    @released : Time::Instant?

    # Least time between a release and the next press, above libinput's
    # button debounce window.
    private RELEASE_GAP = 40.milliseconds

    def initialize(@guard : Guard, @area : Area, @settle : Time::Span)
      @device = @guard.device(@settle, "#{StopWatch::PREFIX} pointer #{Process.pid}",
        keys: Button.values.map(&.value),
        rels: [Codes::REL_WHEEL, Codes::REL_HWHEEL, Codes::REL_WHEEL_HI_RES, Codes::REL_HWHEEL_HI_RES],
        abs: [{Codes::ABS_X, 0, Codes::ABS_MAX, 0}, {Codes::ABS_Y, 0, Codes::ABS_MAX, 0}])
    end

    protected def send_motion(x : Float64, y : Float64) : Nil
      after_release
      ux, uy = @area.units(x, y)
      @guard.emit(@device, { {LibSys::EV_ABS, Codes::ABS_X, ux}, {LibSys::EV_ABS, Codes::ABS_Y, uy} })
    end

    protected def send_relative(dx : Float64, dy : Float64) : Nil
      after_release
      device = @relative ||= @guard.device(@settle, "#{StopWatch::PREFIX} mouse #{Process.pid}",
        keys: [Button::Left.value], rels: [Codes::REL_X, Codes::REL_Y])
      x = @remainder[0] + dx
      y = @remainder[1] + dy
      @remainder = {x - x.round, y - y.round}
      @guard.emit(device, { {LibSys::EV_REL, Codes::REL_X, x.round.to_i32}, {LibSys::EV_REL, Codes::REL_Y, y.round.to_i32} })
    end

    protected def send_button(button : Button, pressed : Bool) : Nil
      # libinput drops a release and press closer together than its 25 ms
      # debounce window as switch bounce, turning a double click into one
      after_release if pressed
      @guard.emit(@device, { {LibSys::EV_KEY, button.value, pressed ? 1 : 0} })
      @released = Time.instant unless pressed
    end

    # Waits out libinput's debounce window after a release. libinput holds
    # the release back for that window but passes motion and the wheel at
    # once, so a move right after a click would reach the program before
    # the release: the click would land where the pointer went.
    private def after_release : Nil
      released = @released || return
      wait = RELEASE_GAP - released.elapsed
      sleep wait if wait.positive?
      @released = nil
    end

    protected def send_wheel(dx : Int32, dy : Int32) : Nil
      after_release
      events = [] of {UInt16, UInt16, Int32}
      unless dy == 0
        events << {LibSys::EV_REL, Codes::REL_WHEEL, -dy} << {LibSys::EV_REL, Codes::REL_WHEEL_HI_RES, -dy * 120}
      end
      unless dx == 0
        events << {LibSys::EV_REL, Codes::REL_HWHEEL, dx} << {LibSys::EV_REL, Codes::REL_HWHEEL_HI_RES, dx * 120}
      end
      @guard.emit(@device, events) unless events.empty?
    end

    # A touchpad 100 mm square, 40 units a millimetre. libinput scrolls
    # about a logical pixel per unit two fingers move.
    private PAD_SIZE       = 4000
    private PAD_RESOLUTION =   40

    # Where the fingers rest on the touchpad, or nil while they are up.
    @pad_fingers : {Float64, Float64}?

    protected def send_scroll(dx : Float64, dy : Float64) : Nil
      after_release
      pad = touchpad
      events = [] of {UInt16, UInt16, Int32}
      x, y = @pad_fingers || begin
        start = {PAD_SIZE / 2 - dx.sign * PAD_SIZE * 0.4, PAD_SIZE / 2 - dy.sign * PAD_SIZE * 0.4}
        2.times do |finger|
          events << {LibSys::EV_ABS, Codes::ABS_MT_SLOT, finger} << {LibSys::EV_ABS, Codes::ABS_MT_TRACKING_ID, finger + 1}
          events << {LibSys::EV_ABS, Codes::ABS_MT_POSITION_X, (start[0] + finger * 400).round.to_i32}
          events << {LibSys::EV_ABS, Codes::ABS_MT_POSITION_Y, start[1].round.to_i32}
        end
        events << {LibSys::EV_KEY, Codes::BTN_TOUCH, 1} << {LibSys::EV_KEY, Codes::BTN_TOOL_DOUBLETAP, 1}
        events << {LibSys::EV_ABS, Codes::ABS_X, start[0].round.to_i32} << {LibSys::EV_ABS, Codes::ABS_Y, start[1].round.to_i32}
        @guard.emit(pad, events)
        events.clear
        start
      end
      # the fingers move along the scroll, as with natural scrolling off
      x = (x + dx).clamp(0.0, PAD_SIZE - 400.0)
      y = (y + dy).clamp(0.0, PAD_SIZE.to_f)
      @pad_fingers = {x, y}
      2.times do |finger|
        events << {LibSys::EV_ABS, Codes::ABS_MT_SLOT, finger}
        events << {LibSys::EV_ABS, Codes::ABS_MT_POSITION_X, (x + finger * 400).round.to_i32}
        events << {LibSys::EV_ABS, Codes::ABS_MT_POSITION_Y, y.round.to_i32}
      end
      events << {LibSys::EV_ABS, Codes::ABS_X, x.round.to_i32} << {LibSys::EV_ABS, Codes::ABS_Y, y.round.to_i32}
      @guard.emit(pad, events)
    end

    protected def send_scroll_stop(horizontal : Bool, vertical : Bool) : Nil
      return unless @pad_fingers
      @pad_fingers = nil
      events = [] of {UInt16, UInt16, Int32}
      2.times do |finger|
        events << {LibSys::EV_ABS, Codes::ABS_MT_SLOT, finger} << {LibSys::EV_ABS, Codes::ABS_MT_TRACKING_ID, -1}
      end
      events << {LibSys::EV_KEY, Codes::BTN_TOUCH, 0} << {LibSys::EV_KEY, Codes::BTN_TOOL_DOUBLETAP, 0}
      @guard.emit(touchpad, events)
    end

    # Returns the touchpad, made on first use.
    private def touchpad : Uinput
      @touchpad ||= @guard.device(@settle, "#{StopWatch::PREFIX} touchpad #{Process.pid}",
        keys: [Codes::BTN_LEFT, Codes::BTN_TOUCH, Codes::BTN_TOOL_FINGER, Codes::BTN_TOOL_DOUBLETAP],
        props: [Codes::INPUT_PROP_POINTER, Codes::INPUT_PROP_BUTTONPAD],
        abs: [{Codes::ABS_X, 0, PAD_SIZE, PAD_RESOLUTION}, {Codes::ABS_Y, 0, PAD_SIZE, PAD_RESOLUTION},
              {Codes::ABS_MT_SLOT, 0, 1, 0}, {Codes::ABS_MT_TRACKING_ID, 0, 65535, 0},
              {Codes::ABS_MT_POSITION_X, 0, PAD_SIZE, PAD_RESOLUTION},
              {Codes::ABS_MT_POSITION_Y, 0, PAD_SIZE, PAD_RESOLUTION}])
    end
  end

  # A touchscreen on a `Live` session, with up to ten fingers.
  #
  # Positions are logical pixels of the workspace, mapped over `#area`.
  class Touch
    FINGERS = 10

    # Returns the rectangle the compositor maps the touchscreen onto,
    # `{x, y, width, height}`; the whole workspace until set.
    getter area : {Float64, Float64, Float64, Float64}
    @fingers = Array(Int32?).new(FINGERS, nil)
    @tracking = 0
    @device : Uinput

    protected def initialize(@guard : Guard, area : Area, settle : Time::Span)
      @area = {area.x, area.y, area.width, area.height}
      @device = @guard.device(settle, "#{StopWatch::PREFIX} touch #{Process.pid}",
        keys: [Codes::BTN_TOUCH], props: [Codes::INPUT_PROP_DIRECT],
        abs: [{Codes::ABS_X, 0, Codes::ABS_MAX, 0}, {Codes::ABS_Y, 0, Codes::ABS_MAX, 0},
              {Codes::ABS_MT_SLOT, 0, FINGERS - 1, 0}, {Codes::ABS_MT_TRACKING_ID, 0, 65535, 0},
              {Codes::ABS_MT_POSITION_X, 0, Codes::ABS_MAX, 0}, {Codes::ABS_MT_POSITION_Y, 0, Codes::ABS_MAX, 0}])
    end

    # Sets the rectangle the compositor maps the touchscreen onto; needed
    # when it maps it onto one screen of several.
    def area=(area : {Number, Number, Number, Number}) : Nil
      @area = {area[0].to_f, area[1].to_f, area[2].to_f, area[3].to_f}
    end

    # Puts *finger* (0 to 9) down at (*x*, *y*).
    def down(x : Number, y : Number, finger : Int32 = 0) : Nil
      check(finger)
      return move(x, y, finger) if @fingers[finger]
      @tracking = (@tracking + 1) % 65536
      first = @fingers.none?
      @fingers[finger] = @tracking
      events = position(x, y, finger)
      events.insert(1, {LibSys::EV_ABS, Codes::ABS_MT_TRACKING_ID, @tracking})
      events << {LibSys::EV_KEY, Codes::BTN_TOUCH, 1} if first
      @guard.emit(@device, events)
    end

    # Moves *finger*, which is down, to (*x*, *y*).
    def move(x : Number, y : Number, finger : Int32 = 0) : Nil
      check(finger)
      raise ArgumentError.new("finger #{finger} is not down") unless @fingers[finger]
      @guard.emit(@device, position(x, y, finger))
    end

    # Lifts *finger*.
    def up(finger : Int32 = 0) : Nil
      check(finger)
      return unless @fingers[finger]
      @fingers[finger] = nil
      events = [{LibSys::EV_ABS, Codes::ABS_MT_SLOT, finger}, {LibSys::EV_ABS, Codes::ABS_MT_TRACKING_ID, -1}]
      events << {LibSys::EV_KEY, Codes::BTN_TOUCH, 0} if @fingers.none?
      @guard.emit(@device, events)
    end

    # Returns true while *finger* is down.
    def down?(finger : Int32 = 0) : Bool
      !!@fingers[finger]?
    end

    # Taps (*x*, *y*) with *finger*.
    def tap(x : Number, y : Number, finger : Int32 = 0) : Nil
      down(x, y, finger)
      up(finger)
    end

    # Puts *finger* down at the first point, moves it through the others
    # and lifts it.
    def swipe(points : Enumerable({Number, Number}), finger : Int32 = 0) : Nil
      points.each_with_index do |(x, y), index|
        index == 0 ? down(x, y, finger) : move(x, y, finger)
      end
      up(finger)
    end

    # Lifts every finger.
    def release_all : Nil
      FINGERS.times { |finger| up(finger) }
    end

    private def check(finger : Int32) : Nil
      raise ArgumentError.new("finger #{finger} is not 0 to #{FINGERS - 1}") unless 0 <= finger < FINGERS
    end

    private def position(x : Number, y : Number, finger : Int32) : Array({UInt16, UInt16, Int32})
      ux, uy = Area.new(*@area).units(x.to_f, y.to_f)
      [{LibSys::EV_ABS, Codes::ABS_MT_SLOT, finger},
       {LibSys::EV_ABS, Codes::ABS_MT_POSITION_X, ux}, {LibSys::EV_ABS, Codes::ABS_MT_POSITION_Y, uy},
       {LibSys::EV_ABS, Codes::ABS_X, ux}, {LibSys::EV_ABS, Codes::ABS_Y, uy}]
    end
  end

  # A pen on a screen tablet, on a `Live` session.
  #
  # The pen hovers above the screen, then draws with a pressure from 0 to
  # 1. Positions are logical pixels of the workspace, mapped over `#area`.
  class Tablet
    # A button on the side of the pen, valued by its evdev code.
    enum StylusButton : UInt16
      Primary   = 0x14b
      Secondary = 0x14c
    end

    PRESSURE_MAX = 4095
    # Tilt units per radian.
    TILT_RESOLUTION = 57

    # Returns the rectangle the compositor maps the tablet onto, `{x, y,
    # width, height}`; the whole workspace until set.
    getter area : {Float64, Float64, Float64, Float64}
    # Returns true while the pen is near enough to the screen to point.
    getter? near = false
    # Returns true while the pen touches the screen.
    getter? touching = false
    @held = [] of StylusButton
    @device : Uinput

    protected def initialize(@guard : Guard, area : Area, settle : Time::Span)
      @area = {area.x, area.y, area.width, area.height}
      # Tablets need a resolution: 100 units per millimetre.
      @device = @guard.device(settle, "#{StopWatch::PREFIX} pen #{Process.pid}",
        keys: [Codes::BTN_TOOL_PEN, Codes::BTN_TOUCH] + StylusButton.values.map(&.value),
        props: [Codes::INPUT_PROP_DIRECT],
        abs: [{Codes::ABS_X, 0, Codes::ABS_MAX, 100}, {Codes::ABS_Y, 0, Codes::ABS_MAX, 100},
              {Codes::ABS_PRESSURE, 0, PRESSURE_MAX, 0},
              {Codes::ABS_TILT_X, -90, 90, TILT_RESOLUTION}, {Codes::ABS_TILT_Y, -90, 90, TILT_RESOLUTION}])
    end

    # Sets the rectangle the compositor maps the tablet onto; needed when
    # it maps it onto one screen of several.
    def area=(area : {Number, Number, Number, Number}) : Nil
      @area = {area[0].to_f, area[1].to_f, area[2].to_f, area[3].to_f}
    end

    # Holds the pen above (*x*, *y*), lifting it if it touches; *tilt_x*
    # and *tilt_y* lean it in degrees (positive: right and toward the user).
    def hover(x : Number, y : Number, *, tilt_x : Int32 = 0, tilt_y : Int32 = 0) : Nil
      events = pen(x, y, 0.0, tilt_x, tilt_y)
      events << {LibSys::EV_KEY, Codes::BTN_TOUCH, 0} if @touching
      @touching = false
      @guard.emit(@device, events)
    end

    # Touches the screen at (*x*, *y*) with *pressure* from 0 to 1, or
    # moves the touching pen there.
    def draw(x : Number, y : Number, pressure : Float64 = 1.0, *, tilt_x : Int32 = 0, tilt_y : Int32 = 0) : Nil
      raise ArgumentError.new("pressure #{pressure} is not 0 to 1") unless 0.0 <= pressure <= 1.0
      events = pen(x, y, pressure, tilt_x, tilt_y)
      events << {LibSys::EV_KEY, Codes::BTN_TOUCH, 1} unless @touching
      @touching = true
      @guard.emit(@device, events)
    end

    # Hovers over the first point, draws through all of them with
    # *pressure* and lifts the pen.
    def stroke(points : Enumerable({Number, Number}), pressure : Float64 = 1.0) : Nil
      points.each_with_index do |(x, y), index|
        hover(x, y) if index == 0
        draw(x, y, pressure)
      end
      lift
    end

    # Lifts the pen off the screen; it keeps hovering.
    def lift : Nil
      return unless @touching
      @touching = false
      @guard.emit(@device, { {LibSys::EV_ABS, Codes::ABS_PRESSURE, 0}, {LibSys::EV_KEY, Codes::BTN_TOUCH, 0} })
    end

    # Takes the pen away from the screen.
    def leave : Nil
      lift
      @held.dup.each { |button| release(button) }
      return unless @near
      @near = false
      @guard.emit(@device, { {LibSys::EV_KEY, Codes::BTN_TOOL_PEN, 0} })
    end

    # Presses *button* on the pen, which must be near the screen.
    def press(button : StylusButton = StylusButton::Primary) : Nil
      raise ArgumentError.new("the pen is not near the screen; hover first") unless @near
      return if @held.includes?(button)
      @held << button
      @guard.emit(@device, { {LibSys::EV_KEY, button.value, 1} })
    end

    # Releases *button*.
    def release(button : StylusButton = StylusButton::Primary) : Nil
      return unless @held.delete(button)
      @guard.emit(@device, { {LibSys::EV_KEY, button.value, 0} })
    end

    # Returns true while *button* is down.
    def held?(button : StylusButton) : Bool
      @held.includes?(button)
    end

    # Lifts the pen, releases its buttons and takes it away.
    def release_all : Nil
      leave
    end

    private def pen(x : Number, y : Number, pressure : Float64, tilt_x : Int32, tilt_y : Int32) : Array({UInt16, UInt16, Int32})
      ux, uy = Area.new(*@area).units(x.to_f, y.to_f)
      events = [{LibSys::EV_ABS, Codes::ABS_X, ux}, {LibSys::EV_ABS, Codes::ABS_Y, uy},
                {LibSys::EV_ABS, Codes::ABS_PRESSURE, (pressure * PRESSURE_MAX).round.to_i32},
                {LibSys::EV_ABS, Codes::ABS_TILT_X, tilt_x.clamp(-90, 90)},
                {LibSys::EV_ABS, Codes::ABS_TILT_Y, tilt_y.clamp(-90, 90)}]
      events << {LibSys::EV_KEY, Codes::BTN_TOOL_PEN, 1} unless @near
      @near = true
      events
    end
  end
end
