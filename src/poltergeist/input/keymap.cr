module Poltergeist
  # An XKB keymap, and the key and modifiers that type each character it
  # can produce without AltGr.
  private class Keymap
    getter to_unsafe : Void*
    getter text : String
    @chars = {'\n' => {Key::Enter, Mods::None}} of Char => {Key, Mods}

    # Returns the keymap of *layout* and *variant*, as setxkbmap names them.
    def self.new(layout : String, variant : String) : Keymap
      names = LibXkb::RuleNames.new(rules: "evdev".to_unsafe, model: "pc105".to_unsafe, layout: layout.to_unsafe,
        variant: variant.to_unsafe, options: ::Pointer(UInt8).null)
      keymap = compile { |context| LibXkb.xkb_keymap_new_from_names(context, pointerof(names), 0) }
      raise ArgumentError.new("unknown keyboard layout #{layout.inspect} #{variant.inspect}") if keymap.null?
      new(keymap)
    end

    # Returns the keymap a compositor sent as *text*.
    def self.new(text : String) : Keymap
      keymap = compile { |context| LibXkb.xkb_keymap_new_from_string(context, text, LibXkb::KEYMAP_FORMAT_TEXT_V1, 0) }
      raise Error.new("the compositor sent a keymap XKB cannot read") if keymap.null?
      new(keymap)
    end

    private def self.compile(& : Void* -> Void*) : Void*
      context = LibXkb.xkb_context_new(0)
      raise Error.new("cannot create an XKB context") if context.null?
      # Failures raise; xkbcommon's own report is noise.
      LibXkb.xkb_context_set_log_level(context, LibXkb::LOG_LEVEL_CRITICAL)
      keymap = yield context
      LibXkb.xkb_context_unref(context)
      keymap
    end

    def initialize(@to_unsafe : Void*)
      raw = LibXkb.xkb_keymap_get_as_string(@to_unsafe, LibXkb::KEYMAP_FORMAT_TEXT_V1)
      @text = String.new(raw)
      LibC.free(raw.as(Void*))
      index_characters
    end

    # Lower keycodes win, so digits come from the main row, not the keypad.
    private def index_characters : Nil
      (LibXkb.xkb_keymap_min_keycode(@to_unsafe)..LibXkb.xkb_keymap_max_keycode(@to_unsafe)).each do |code|
        key = Key.from_value?(code.to_i32 - 8) || next
        {Mods::None, Mods::Shift}.each_with_index do |mods, level|
          count = LibXkb.xkb_keymap_key_get_syms_by_level(@to_unsafe, code, 0, level, out syms)
          next unless count == 1
          value = LibXkb.xkb_keysym_to_utf32(syms[0])
          next if value == 0 || value > Char::MAX_CODEPOINT
          @chars[value.unsafe_chr] ||= {key, mods}
        end
      end
    end

    # Returns the key and modifiers that type *char*.
    def lookup(char : Char) : {Key, Mods}
      @chars[char]? || raise ArgumentError.new("the keyboard layout cannot type #{char.inspect}")
    end

    def finalize
      LibXkb.xkb_keymap_unref(@to_unsafe)
    end
  end
end
