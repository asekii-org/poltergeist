module Poltergeist
  # The seat's input method: composes text into the focused text field the
  # way an IME does, through zwp_input_method_v2.
  #
  # The state comes from the focused program's text input; it changes once
  # that program has handled its events, so let it run before reading it.
  #
  # ```
  # session.input_method.active? # => true
  # session.input_method.preedit("ni")
  # session.input_method.commit("你")
  # session.input_method.delete_surrounding(before: 1) # the character before the cursor
  # ```
  class InputMethod
    # What the text field is for.
    enum Purpose : UInt32
      Normal
      Alpha
      Digits
      Number
      Phone
      Url
      Email
      Name
      Password
      Pin
      Date
      Time
      Datetime
      Terminal
    end

    # How the text field wants text treated.
    @[Flags]
    enum Hints : UInt32
      Completion         =   0x1
      Spellcheck         =   0x2
      AutoCapitalization =   0x4
      Lowercase          =   0x8
      Uppercase          =  0x10
      Titlecase          =  0x20
      HiddenText         =  0x40
      SensitiveData      =  0x80
      Latin              = 0x100
      Multiline          = 0x200
    end

    private record State, active : Bool = false, text : String? = nil, cursor : Int32 = 0, anchor : Int32 = 0,
      purpose : Purpose = Purpose::Normal, hints : Hints = Hints::None

    @proxy : Wayland::Protocol::ZwpInputMethodV2
    @state = State.new
    @pending = State.new
    @serial = 0_u32
    @unavailable = false

    protected def initialize(@client : Client)
      seat = @client.bind(Wayland::Protocol::WlSeat)
      @proxy = @client.bind(Wayland::Protocol::ZwpInputMethodManagerV2)
        .get_input_method(seat, @client.queue) { |_, _, event| handle(event) }
      @client.roundtrip
    end

    private def handle(event : Wayland::Protocol::ZwpInputMethodV2::Event) : Nil
      case event
      when Wayland::Protocol::ZwpInputMethodV2::Event::Activate
        @pending = State.new(active: true)
      when Wayland::Protocol::ZwpInputMethodV2::Event::Deactivate
        @pending = State.new
      when Wayland::Protocol::ZwpInputMethodV2::Event::SurroundingText
        @pending = @pending.copy_with(text: event.text, cursor: event.cursor.to_i32, anchor: event.anchor.to_i32)
      when Wayland::Protocol::ZwpInputMethodV2::Event::ContentType
        @pending = @pending.copy_with(hints: Hints.new(event.hint.raw), purpose: Purpose.new(event.purpose.raw))
      when Wayland::Protocol::ZwpInputMethodV2::Event::Done
        @serial &+= 1
        @state = @pending
      when Wayland::Protocol::ZwpInputMethodV2::Event::Unavailable
        @unavailable = true
      end
    end

    # Returns whether a text field has focus and takes input.
    def active? : Bool
      update.active
    end

    # Returns the text around the cursor, nil when the field does not tell.
    def surrounding_text : String?
      update.text
    end

    # Returns the cursor's byte offset in `#surrounding_text`.
    def cursor : Int32
      update.cursor
    end

    # Returns the byte offset in `#surrounding_text` where the selection
    # starts; equals `#cursor` without a selection.
    def anchor : Int32
      update.anchor
    end

    def purpose : Purpose
      update.purpose
    end

    def hints : Hints
      update.hints
    end

    # Inserts *text* at the cursor, replacing the preedit text.
    def commit(text : String) : Nil
      send { @proxy.commit_string(text) }
    end

    # Shows *text* as preedit text, with the cursor or selection between
    # byte offsets *cursor_begin* and *cursor_end*; an empty *text* clears
    # it.
    def preedit(text : String, cursor_begin : Int32 = text.bytesize, cursor_end : Int32 = cursor_begin) : Nil
      send { @proxy.set_preedit_string(text, cursor_begin, cursor_end) }
    end

    # Deletes *before* bytes before the cursor and *after* bytes after it.
    def delete_surrounding(before : Int32 = 0, after : Int32 = 0) : Nil
      raise ArgumentError.new("byte counts must not be negative") if before < 0 || after < 0
      send { @proxy.delete_surrounding_text(before.to_u32, after.to_u32) }
    end

    private def send(&) : Nil
      update
      yield
      @proxy.commit(@serial)
      @client.roundtrip
    end

    private def update : State
      @client.roundtrip
      raise Error.new("another input method holds the seat") if @unavailable
      @state
    end
  end
end
