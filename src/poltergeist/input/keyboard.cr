module Poltergeist
  # A keyboard that presses keys for the program under test.
  #
  # Keys go to the window with keyboard focus. Methods return once the
  # compositor has handled the input.
  abstract class Keyboard
    @held = [] of Key

    protected def initialize(@keymap : Keymap)
    end

    protected abstract def send_key(key : Key, pressed : Bool) : Nil

    # Presses *key* and keeps it down.
    def press(key : Key) : Nil
      return if @held.includes?(key)
      @held << key
      send_key(key, true)
    end

    # Releases *key*.
    def release(key : Key) : Nil
      return unless @held.delete(key)
      send_key(key, false)
    end

    # Returns true while *key* is down.
    def held?(key : Key) : Bool
      @held.includes?(key)
    end

    # Presses and releases *key*, holding *mods* around it.
    #
    # ```
    # keyboard.tap(:s, :control)
    # ```
    def tap(key : Key, mods : Mods = Mods::None) : Nil
      hold(mods) do
        press(key)
        release(key)
      end
    end

    # Holds *mods* down while the block runs.
    def hold(mods : Mods, &) : Nil
      keys = mods.keys.reject { |key| held?(key) }
      keys.each { |key| press(key) }
      begin
        yield
      ensure
        keys.reverse_each { |key| release(key) }
      end
    end

    # Types *text* key by key with the session's keyboard layout.
    #
    # Raises `ArgumentError` before typing anything when the layout cannot
    # type a character of *text* (AltGr levels are not used).
    def type(text : String) : Nil
      strokes = text.chars.map { |char| @keymap.lookup(char) }
      strokes.each { |key, mods| tap(key, mods) }
    end

    # Releases every key still down.
    def release_all : Nil
      @held.reverse.each { |key| release(key) }
    end
  end
end
