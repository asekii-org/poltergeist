require "../harness/device"
require "../harness/input"
require "./accessibility"

# :nodoc:
# A window of a `Desktop`; *area* is its content in logical pixels of the
# desktop.
record Poltergeist::MCP::View, id : String, app_id : String, title : String, pid : Int64,
  area : Harness::Rect, focused : Bool, state : String do
  def describe : String
    "#{id}: #{app_id.presence || "(no app id)"} #{title.inspect} pid #{pid}, " \
    "#{area.width}x#{area.height} at #{area.x},#{area.y}, #{state}#{", focused" if focused}"
  end
end

# :nodoc:
# Where programs run and how tools reach them: a nested session or the
# running desktop. Coordinates are logical pixels of the desktop.
abstract class Poltergeist::MCP::Desktop
  include Harness::Device

  # The states `#state` can ask for.
  STATES = {"normal", "maximized", "fullscreen", "minimized"}

  # Returns the rectangle around every screen.
  abstract def area : Harness::Rect
  # Returns one line about the session.
  abstract def describe : String
  # Returns the arguments of `session_open` that open one like this, and
  # its `scale` unless 1.
  abstract def settings : Hash(String, JSON::Any)
  # Returns the environment programs need to appear here; nil unsets.
  abstract def env : Hash(String, String?)
  # Returns the windows, the topmost last.
  abstract def windows : Array(View)
  # Gives *view* the keyboard focus, and keys to nothing else from now on.
  abstract def focus(view : View) : Nil
  # Raises unless keys can be sent without guessing who gets them; *view*
  # is the window the caller named.
  abstract def check_keys(view : View?) : Nil

  # The window the pointer is meant for, nil for whatever is there.
  property aimed : View?

  # Raises unless input may be sent now.
  def check_input : Nil
  end

  abstract def close_window(view : View) : Nil
  # Puts the window's content at *x*, *y* in *width* × *height*.
  abstract def place(view : View, x : Int32, y : Int32, width : Int32, height : Int32) : Nil
  # Brings the window into one of `STATES`.
  abstract def state(view : View, state : String) : Nil
  # Returns a picture of *area* as shown.
  abstract def shot(area : Harness::Rect) : Harness::Image
  # Returns a picture of the window's content and the part of the desktop
  # it shows.
  abstract def shot(view : View) : {Harness::Image, Harness::Rect}
  abstract def clipboard(primary : Bool) : Clipboard
  # Returns the reader of the controls programs report here; raises when
  # there is none.
  abstract def accessibility : Accessibility
  abstract def close : Nil

  # Closes the session as the process ends, perhaps during a call that uses
  # it.
  def abandon : Nil
    close
  end

  # Returns the part of *rect* that is on the desktop; raises when none is.
  def clip(rect : Harness::Rect) : Harness::Rect
    all = area
    x = Math.max(rect.x, all.x)
    y = Math.max(rect.y, all.y)
    width = Math.min(rect.x + rect.width, all.x + all.width) - x
    height = Math.min(rect.y + rect.height, all.y + all.height) - y
    raise Failure.new("nothing of that area is on the screen") unless width > 0 && height > 0
    Harness::Rect.new(x, y, width, height)
  end

  # Returns when the picture last changed or something was done that may
  # change it; nil when only comparing pictures tells.
  def changed_at : Time::Instant?
    nil
  end

  # Notes that something was done that may change the picture soon.
  def touch : Nil
  end

  # Returns the pause between the keys of typed text.
  def typing_delay : Time::Span
    8.milliseconds
  end

  # Returns what the agent must know about the input it just sent.
  def warnings : Array(String)
    [] of String
  end

  # Returns the session when it is nested; raises otherwise, as *feature*
  # needs one.
  def nested(feature : String) : Nested
    raise Failure.new("#{feature} needs a nested session")
  end

  # Returns the session when it is live; raises otherwise, as *feature*
  # needs one.
  def live(feature : String) : Live
    raise Failure.new("#{feature} needs a live session")
  end
end
