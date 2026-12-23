module Poltergeist
  # A mouse and touchpad that point and click for the program under test.
  #
  # Positions are logical pixels from the top-left corner of the screen.
  # Methods return once the compositor has handled the input.
  abstract class Pointer
    @held = [] of Button
    @scrolled = {false, false}

    protected abstract def send_motion(x : Float64, y : Float64) : Nil
    protected abstract def send_relative(dx : Float64, dy : Float64) : Nil
    protected abstract def send_button(button : Button, pressed : Bool) : Nil
    protected abstract def send_wheel(dx : Int32, dy : Int32) : Nil
    protected abstract def send_scroll(dx : Float64, dy : Float64) : Nil
    protected abstract def send_scroll_stop(horizontal : Bool, vertical : Bool) : Nil

    # Moves the pointer to (*x*, *y*).
    def move_to(x : Number, y : Number) : Nil
      send_motion(x.to_f64, y.to_f64)
    end

    # Moves the pointer by (*dx*, *dy*), as a mouse does; programs with the
    # pointer locked see only such motion.
    def move_by(dx : Number, dy : Number) : Nil
      send_relative(dx.to_f64, dy.to_f64)
    end

    # Presses *button* and keeps it down.
    def press(button : Button = Button::Left) : Nil
      return if @held.includes?(button)
      @held << button
      send_button(button, true)
    end

    # Releases *button*.
    def release(button : Button = Button::Left) : Nil
      return unless @held.delete(button)
      send_button(button, false)
    end

    # Returns true while *button* is down.
    def held?(button : Button) : Bool
      @held.includes?(button)
    end

    # Clicks *button* *count* times in a row, as a double click with
    # `count: 2`.
    def click(button : Button = Button::Left, count : Int32 = 1) : Nil
      count.times do
        press(button)
        release(button)
      end
    end

    # Turns the mouse wheel *dy* notches down (negative: up) and *dx*
    # notches right.
    def wheel(dy : Int32 = 0, dx : Int32 = 0) : Nil
      send_wheel(dx, dy)
    end

    # Scrolls *dy* pixels down and *dx* pixels right with fingers on a
    # touchpad; `#scroll_end` lifts them.
    def scroll(dy : Number = 0, dx : Number = 0) : Nil
      @scrolled = {@scrolled[0] || dx != 0, @scrolled[1] || dy != 0}
      send_scroll(dx.to_f64, dy.to_f64)
    end

    # Lifts the fingers that `#scroll` put on the touchpad.
    def scroll_end : Nil
      horizontal, vertical = @scrolled
      return unless horizontal || vertical
      @scrolled = {false, false}
      send_scroll_stop(horizontal, vertical)
    end

    # Releases every button still down.
    def release_all : Nil
      @held.reverse.each { |button| release(button) }
    end
  end
end
