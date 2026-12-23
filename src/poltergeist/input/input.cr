module Poltergeist
  # A key, valued by its Linux evdev code.
  enum Key : UInt16
    Escape         =   1
    Digit1         =   2
    Digit2         =   3
    Digit3         =   4
    Digit4         =   5
    Digit5         =   6
    Digit6         =   7
    Digit7         =   8
    Digit8         =   9
    Digit9         =  10
    Digit0         =  11
    Minus          =  12
    Equal          =  13
    Backspace      =  14
    Tab            =  15
    Q              =  16
    W              =  17
    E              =  18
    R              =  19
    T              =  20
    Y              =  21
    U              =  22
    I              =  23
    O              =  24
    P              =  25
    LeftBracket    =  26
    RightBracket   =  27
    Enter          =  28
    LeftControl    =  29
    A              =  30
    S              =  31
    D              =  32
    F              =  33
    G              =  34
    H              =  35
    J              =  36
    K              =  37
    L              =  38
    Semicolon      =  39
    Apostrophe     =  40
    Grave          =  41
    LeftShift      =  42
    Backslash      =  43
    Z              =  44
    X              =  45
    C              =  46
    V              =  47
    B              =  48
    N              =  49
    M              =  50
    Comma          =  51
    Period         =  52
    Slash          =  53
    RightShift     =  54
    KeypadMultiply =  55
    LeftAlt        =  56
    Space          =  57
    CapsLock       =  58
    F1             =  59
    F2             =  60
    F3             =  61
    F4             =  62
    F5             =  63
    F6             =  64
    F7             =  65
    F8             =  66
    F9             =  67
    F10            =  68
    NumLock        =  69
    ScrollLock     =  70
    Keypad7        =  71
    Keypad8        =  72
    Keypad9        =  73
    KeypadSubtract =  74
    Keypad4        =  75
    Keypad5        =  76
    Keypad6        =  77
    KeypadAdd      =  78
    Keypad1        =  79
    Keypad2        =  80
    Keypad3        =  81
    Keypad0        =  82
    KeypadDecimal  =  83
    IntlBackslash  =  86
    F11            =  87
    F12            =  88
    KeypadEnter    =  96
    RightControl   =  97
    KeypadDivide   =  98
    PrintScreen    =  99
    RightAlt       = 100
    Home           = 102
    Up             = 103
    PageUp         = 104
    Left           = 105
    Right          = 106
    End            = 107
    Down           = 108
    PageDown       = 109
    Insert         = 110
    Delete         = 111
    Mute           = 113
    VolumeDown     = 114
    VolumeUp       = 115
    KeypadEqual    = 117
    Pause          = 119
    LeftSuper      = 125
    RightSuper     = 126
    Menu           = 127
    MediaNext      = 163
    MediaPlayPause = 164
    MediaPrevious  = 165
    MediaStop      = 166
    F13            = 183
    F14            = 184
    F15            = 185
    F16            = 186
    F17            = 187
    F18            = 188
    F19            = 189
    F20            = 190
    F21            = 191
    F22            = 192
    F23            = 193
    F24            = 194
  end

  # Modifiers held around a key, each by its left-hand key.
  @[Flags]
  enum Mods
    Shift
    Control
    Alt
    Super

    protected def keys : Array(Key)
      keys = [] of Key
      keys << Key::LeftShift if shift?
      keys << Key::LeftControl if control?
      keys << Key::LeftAlt if alt?
      keys << Key::LeftSuper if super?
      keys
    end
  end

  # A mouse button, valued by its Linux evdev code.
  enum Button : UInt16
    Left    = 0x110
    Right   = 0x111
    Middle  = 0x112
    Back    = 0x113
    Forward = 0x114
  end
end
