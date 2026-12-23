module Poltergeist
  # A window in a `Nested` session, as listed by `Nested#windows`.
  #
  # `#x`, `#y`, `#width` and `#height` give the window's content area in
  # logical pixels of the output, without borders or title bar.
  struct Window
    # Returns sway's id of the window, for commands like `[con_id=ID] focus`.
    getter id : Int64
    getter app_id : String?
    getter title : String?
    getter pid : Int32
    getter x : Int32
    getter y : Int32
    getter width : Int32
    getter height : Int32
    getter? focused : Bool
    getter? fullscreen : Bool
    getter? urgent : Bool

    # :nodoc:
    def initialize(@id, @app_id, @title, @pid, @x, @y, @width, @height, @focused, @fullscreen = false, @urgent = false)
    end
  end
end
