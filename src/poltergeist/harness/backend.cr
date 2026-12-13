require "./app"
require "./case"
require "./image"
require "./keymap"

# :nodoc:
# Where the app runs and how the harness reaches it: placing the window,
# input, screenshots, the clipboard. Coordinates are logical pixels relative
# to the window's client area; key and button codes are evdev codes.
abstract class Poltergeist::Harness::Backend
  class Error < Exception
  end

  BTN_LEFT   = 0x110_u16
  BTN_RIGHT  = 0x111_u16
  BTN_MIDDLE = 0x112_u16

  getter keymap : Keymap

  def initialize(@keymap : Keymap)
  end

  # Returns the program and arguments that start the app with *args*.
  def command(binary : String, args : Array(String)) : {String, Array(String)}
    {binary, args}
  end

  # Types with the xkb *layout* and *variant* from now on; nil for the
  # backend's own. Raises `Error` when the backend cannot switch layouts.
  def layout(layout : String?, variant : String?) : Nil
    raise Error.new("layout needs mode sway; this mode types with the desktop's layout") if layout
  end

  # Returns the environment to add for the app of *app_id* in *dir*.
  def env(app_id : String, dir : String) : Hash(String, String?)
    tool_env
  end

  # Returns the environment that points programs at the backend's session.
  def tool_env : Hash(String, String?)
    {} of String => String?
  end

  # True when the backend takes over the user's keyboard and pointer.
  def grabs_input? : Bool
    false
  end

  # True once the user stopped the run from a real keyboard.
  def stopped? : Bool
    false
  end

  # Waits until *app*'s window is up, then places and focuses it.
  abstract def open(app : App, test : Case, timeout : Time::Span) : Nil
  # Gives the window the keyboard focus again if it lost it.
  abstract def focus : Nil
  # Returns the client area in logical desktop pixels.
  abstract def client : Rect
  abstract def shot : Image
  # Resizes the client area to *width* x *height* logical pixels.
  abstract def resize(width : Int32, height : Int32) : Nil
  # Asks the window to close.
  abstract def close_window : Nil
  abstract def title : String?
  # Returns the window's state: `normal`, `maximized`, `fullscreen` or
  # `minimized`; nil without a window.
  abstract def window_state : String?
  # Gives the keyboard focus to no window of the app until the next step
  # that types or `#focus`.
  abstract def unfocus : Nil

  # Leaves the keyboard focus where the desktop puts it, such as on a
  # dock of the app, until `#focus`.
  def free_focus : Nil
  end

  # Returns whether the window asks for attention (urgent).
  abstract def attention? : Bool
  # Returns the room docks and panels keep windows off on the window's
  # screen: `{top, right, bottom, left}` logical pixels.
  abstract def reserved : {Int32, Int32, Int32, Int32}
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

  # Shows *text* as an input method's preedit text in the focused field.
  def preedit(text : String) : Nil
    raise Error.new("preedit needs mode sway; this mode has no input method of the harness")
  end

  # Commits *text* as an input method does.
  def commit(text : String) : Nil
    raise Error.new("commit needs mode sway; this mode has no input method of the harness")
  end

  # Returns the clipboard's text, empty when it holds none.
  abstract def clipboard : String
  # Puts *text* on the clipboard.
  abstract def copy(text : String) : Nil

  # Ends the case of *app*: the window goes away.
  def finish(app : App) : Nil
  end

  # Releases everything the backend holds.
  def close : Nil
  end
end

# :nodoc:
# The backends: `KDE` and `Sway`.
module Poltergeist::Harness::Backends
end
