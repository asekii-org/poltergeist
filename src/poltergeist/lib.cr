module Poltergeist
  # :nodoc:
  @[Link("xkbcommon")]
  lib LibXkb
    KEYMAP_FORMAT_TEXT_V1  = 1
    KEY_UP                 = 0
    KEY_DOWN               = 1
    STATE_MODS_DEPRESSED   = 1 << 0
    STATE_MODS_LATCHED     = 1 << 1
    STATE_MODS_LOCKED      = 1 << 2
    STATE_LAYOUT_EFFECTIVE = 1 << 7

    struct RuleNames
      rules : UInt8*
      model : UInt8*
      layout : UInt8*
      variant : UInt8*
      options : UInt8*
    end

    fun xkb_context_new(flags : Int32) : Void*
    LOG_LEVEL_CRITICAL = 10
    fun xkb_context_set_log_level(context : Void*, level : Int32) : Void
    fun xkb_context_unref(context : Void*) : Void
    fun xkb_keymap_new_from_names(context : Void*, names : RuleNames*, flags : Int32) : Void*
    fun xkb_keymap_unref(keymap : Void*) : Void
    fun xkb_keymap_get_as_string(keymap : Void*, format : Int32) : UInt8*
    fun xkb_keymap_min_keycode(keymap : Void*) : UInt32
    fun xkb_keymap_max_keycode(keymap : Void*) : UInt32
    fun xkb_keymap_key_get_syms_by_level(keymap : Void*, key : UInt32, layout : UInt32, level : UInt32,
                                         syms : UInt32**) : Int32
    fun xkb_keysym_to_utf32(keysym : UInt32) : UInt32
    fun xkb_state_new(keymap : Void*) : Void*
    fun xkb_state_unref(state : Void*) : Void
    fun xkb_state_update_key(state : Void*, key : UInt32, direction : Int32) : Int32
    fun xkb_state_serialize_mods(state : Void*, components : Int32) : UInt32
    fun xkb_state_serialize_layout(state : Void*, components : Int32) : UInt32
  end

  # :nodoc:
  # :nodoc:
  lib LibSys
    struct PollFd
      fd : Int32
      events : Int16
      revents : Int16
    end

    POLLIN      =  0x001_i16
    POLLOUT     =  0x004_i16
    MFD_CLOEXEC = 0x0001_u32

    fun memfd_create(name : UInt8*, flags : UInt32) : Int32
    fun ppoll(fds : PollFd*, count : LibC::ULong, timeout : LibC::Timespec*, sigmask : Void*) : Int32
  end
end
