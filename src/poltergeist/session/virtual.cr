module Poltergeist
  # Milliseconds on the monotonic clock, wrapped to the 32 bits Wayland
  # timestamps have.
  protected def self.timestamp : UInt32
    (Time.instant.duration_since(START).total_milliseconds.to_u64 & UInt32::MAX).to_u32
  end

  private START = Time.instant

  # A keyboard made with zwp_virtual_keyboard_v1.
  private class VirtualKeyboard < Keyboard
    @device : Wayland::Protocol::ZwpVirtualKeyboardV1
    @state : Void*

    def initialize(@client : Client, seat : Wayland::Protocol::WlSeat, keymap : Keymap)
      super(keymap)
      @device = @client.bind(Wayland::Protocol::ZwpVirtualKeyboardManagerV1).create_virtual_keyboard(seat, Wayland::NoopData.new)
      @state = LibXkb.xkb_state_new(keymap.to_unsafe)
      upload(keymap.text)
      @client.roundtrip
    end

    # Releases every key and types with *keymap* from now on.
    def keymap=(keymap : Keymap) : Keymap
      release_all
      LibXkb.xkb_state_unref(@state)
      @keymap = keymap
      @state = LibXkb.xkb_state_new(keymap.to_unsafe)
      upload(keymap.text)
      @client.roundtrip
      keymap
    end

    # The keymap goes in a memory file, with the terminating NUL.
    private def upload(text : String) : Nil
      fd = LibSys.memfd_create("poltergeist-keymap", LibSys::MFD_CLOEXEC)
      raise Error.new("cannot create the keymap file") if fd < 0
      begin
        File.open("/proc/self/fd/#{fd}", "w") do |file|
          file << text
          file.write_byte(0_u8)
        end
        @device.keymap(Wayland::Protocol::WlKeyboard::KeymapFormat::XkbV1, fd, (text.bytesize + 1).to_u32)
      ensure
        LibC.close(fd)
      end
    end

    # The compositor does not track the modifiers of a virtual keyboard, so
    # each key is followed by the modifier state it leaves.
    protected def send_key(key : Key, pressed : Bool) : Nil
      @device.key(Poltergeist.timestamp, key.value.to_u32, pressed ? 1_u32 : 0_u32)
      LibXkb.xkb_state_update_key(@state, key.value.to_u32 + 8, pressed ? LibXkb::KEY_DOWN : LibXkb::KEY_UP)
      @device.modifiers(LibXkb.xkb_state_serialize_mods(@state, LibXkb::STATE_MODS_DEPRESSED),
        LibXkb.xkb_state_serialize_mods(@state, LibXkb::STATE_MODS_LATCHED),
        LibXkb.xkb_state_serialize_mods(@state, LibXkb::STATE_MODS_LOCKED),
        LibXkb.xkb_state_serialize_layout(@state, LibXkb::STATE_LAYOUT_EFFECTIVE))
      @client.roundtrip
    end

    def finalize
      LibXkb.xkb_state_unref(@state)
    end
  end

  # A mouse and touchpad made with zwlr_virtual_pointer_v1.
  private class VirtualPointer < Pointer
    # Absolute positions are sent in 1/256 pixels.
    SUBPIXEL = 256

    WHEEL  = Wayland::Protocol::WlPointer::AxisSource::Wheel
    FINGER = Wayland::Protocol::WlPointer::AxisSource::Finger

    VERTICAL   = Wayland::Protocol::WlPointer::Axis::VerticalScroll
    HORIZONTAL = Wayland::Protocol::WlPointer::Axis::HorizontalScroll

    # Value of one wheel notch, as libinput reports it.
    NOTCH = 15.0

    property extent : {Int32, Int32}
    @device : Wayland::Protocol::ZwlrVirtualPointerV1

    def initialize(@client : Client, seat : Wayland::Protocol::WlSeat, @extent : {Int32, Int32})
      @device = @client.bind(Wayland::Protocol::ZwlrVirtualPointerManagerV1).create_virtual_pointer(seat, Wayland::NoopData.new)
      @client.roundtrip
    end

    protected def send_motion(x : Float64, y : Float64) : Nil
      width, height = @extent
      @device.motion_absolute(Poltergeist.timestamp, (x * SUBPIXEL).round.to_u32, (y * SUBPIXEL).round.to_u32,
        (width * SUBPIXEL).to_u32, (height * SUBPIXEL).to_u32)
      frame
    end

    protected def send_relative(dx : Float64, dy : Float64) : Nil
      @device.motion(Poltergeist.timestamp, dx, dy)
      frame
    end

    protected def send_button(button : Button, pressed : Bool) : Nil
      state = pressed ? Wayland::Protocol::WlPointer::ButtonState::Pressed : Wayland::Protocol::WlPointer::ButtonState::Released
      @device.button(Poltergeist.timestamp, button.value.to_u32, state)
      frame
    end

    protected def send_wheel(dx : Int32, dy : Int32) : Nil
      @device.axis_source(WHEEL)
      time = Poltergeist.timestamp
      @device.axis_discrete(time, VERTICAL, NOTCH * dy, dy) unless dy == 0
      @device.axis_discrete(time, HORIZONTAL, NOTCH * dx, dx) unless dx == 0
      frame
    end

    protected def send_scroll(dx : Float64, dy : Float64) : Nil
      @device.axis_source(FINGER)
      time = Poltergeist.timestamp
      @device.axis(time, VERTICAL, dy) unless dy == 0
      @device.axis(time, HORIZONTAL, dx) unless dx == 0
      frame
    end

    protected def send_scroll_stop(horizontal : Bool, vertical : Bool) : Nil
      @device.axis_source(FINGER)
      time = Poltergeist.timestamp
      @device.axis_stop(time, VERTICAL) if vertical
      @device.axis_stop(time, HORIZONTAL) if horizontal
      frame
    end

    private def frame : Nil
      @device.frame
      @client.roundtrip
    end
  end
end
