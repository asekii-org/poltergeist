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
    fun xkb_keymap_new_from_string(context : Void*, string : UInt8*, format : Int32, flags : Int32) : Void*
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
    fun xkb_keymap_num_layouts(keymap : Void*) : UInt32
    fun xkb_keymap_num_levels_for_key(keymap : Void*, key : UInt32, layout : UInt32) : UInt32
    fun xkb_keymap_key_get_mods_for_level(keymap : Void*, key : UInt32, layout : UInt32, level : UInt32,
                                          masks : UInt32*, size : LibC::SizeT) : LibC::SizeT
    fun xkb_keysym_from_name(name : UInt8*, flags : Int32) : UInt32
    fun xkb_utf32_to_keysym(ucs : UInt32) : UInt32
  end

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

    # Linux input events and uinput, from linux/input.h and linux/uinput.h.
    struct InputEvent
      sec : LibC::Long
      usec : LibC::Long
      type : UInt16
      code : UInt16
      value : Int32
    end

    struct InputId
      bustype : UInt16
      vendor : UInt16
      product : UInt16
      version : UInt16
    end

    struct UinputSetup
      id : InputId
      name : StaticArray(UInt8, 80)
      ff_effects_max : UInt32
    end

    struct AbsInfo
      value : Int32
      minimum : Int32
      maximum : Int32
      fuzz : Int32
      flat : Int32
      resolution : Int32
    end

    struct UinputAbsSetup
      code : UInt16
      absinfo : AbsInfo
    end

    EV_SYN = 0x00_u16
    EV_KEY = 0x01_u16
    EV_REL = 0x02_u16
    EV_ABS = 0x03_u16

    UI_DEV_CREATE  =     0x5501_u64
    UI_DEV_DESTROY =     0x5502_u64
    UI_DEV_SETUP   = 0x405c5503_u64
    UI_ABS_SETUP   = 0x401c5504_u64
    UI_SET_EVBIT   = 0x40045564_u64
    UI_SET_KEYBIT  = 0x40045565_u64
    UI_SET_RELBIT  = 0x40045566_u64
    UI_SET_ABSBIT  = 0x40045567_u64
    UI_SET_PROPBIT = 0x4004556e_u64
    EVIOCGRAB      = 0x40044590_u64
    # UI_GET_SYSNAME(64): _IOC(_IOC_READ, 'U', 44, 64)
    UI_GET_SYSNAME = 0x8040552c_u64

    fun ioctl(fd : Int32, request : LibC::ULong, ...) : Int32
    fun memfd_create(name : UInt8*, flags : UInt32) : Int32
    fun ppoll(fds : PollFd*, count : LibC::ULong, timeout : LibC::Timespec*, sigmask : Void*) : Int32
  end
end
