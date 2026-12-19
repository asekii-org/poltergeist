require "./keymap"

# :nodoc:
# What `Input` drives: a keymap and the raw key, button, motion and scroll
# events of one desktop. Key and button codes are evdev codes, positions
# logical pixels.
module Poltergeist::Harness::Device
  BTN_LEFT    = 0x110_u16
  BTN_RIGHT   = 0x111_u16
  BTN_MIDDLE  = 0x112_u16
  BTN_BACK    = 0x113_u16
  BTN_FORWARD = 0x114_u16

  # Returns the keymap text and key combinations are typed with.
  abstract def keymap : Keymap
  abstract def key(code : UInt16, down : Bool) : Nil
  abstract def move(x : Int32, y : Int32) : Nil
  abstract def button(code : UInt16, down : Bool) : Nil
  # Scrolls *dy* wheel clicks down and *dx* right.
  abstract def scroll(dy : Int32, dx : Int32) : Nil
  # Moves two fingers on a touchpad *dy* pixels down and *dx* right,
  # putting them down first.
  abstract def touch_scroll(dy : Float64, dx : Float64) : Nil
  # Lifts the fingers of `#touch_scroll`.
  abstract def touch_lift : Nil
end
