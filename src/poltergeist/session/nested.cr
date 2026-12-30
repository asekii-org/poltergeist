module Poltergeist
  # A headless sway compositor with a virtual keyboard and pointer, for
  # driving Wayland programs in tests.
  #
  # ```
  # Poltergeist::Nested.open do |session|
  #   session.export # programs started from here connect to the session
  #   window = MyApp.open
  #   session.pointer.click
  #   session.keyboard.type("hello")
  # end
  # ```
  class Nested
    # Returns the `WAYLAND_DISPLAY` of the session: a name, or the path of
    # its socket when `XDG_RUNTIME_DIR` is not set.
    getter display : String
    getter keyboard : Keyboard
    getter pointer : Pointer
    # Returns the seat's input method, which composes text into the focused
    # text field.
    getter input_method : InputMethod
    getter output_width : Int32
    getter output_height : Int32
    getter scale : Float64 = 1.0

    @process : Process
    @dir : String
    @client : Client
    @sway : Sway
    @closed = false
    @agent : Agent?
    @data_control : WlrDataControl?
    @clipboard : Clipboard?
    @primary_selection : Clipboard?
    @screencopy : Screencopy?
    @cursors : String?
    # The session's own runtime directory, nil when the process has one.
    @runtime : String?

    private BLANK_THEME = "poltergeist-blank"

    # The names a pointer may ask for: the cursor-shape protocol's and the
    # classic X ones.
    private CURSOR_NAMES = %w(default context-menu help pointer progress wait cell crosshair text vertical-text
      alias copy move no-drop not-allowed grab grabbing e-resize n-resize ne-resize nw-resize s-resize
      se-resize sw-resize w-resize ew-resize ns-resize nesw-resize nwse-resize col-resize row-resize
      all-scroll zoom-in zoom-out dnd-ask all-resize left_ptr xterm hand1 hand2 watch left_ptr_watch
      question_arrow crossed_circle fleur sb_h_double_arrow sb_v_double_arrow top_side bottom_side
      left_side right_side top_left_corner top_right_corner bottom_left_corner bottom_right_corner)

    # Returns whether the *sway* executable can be found.
    def self.available?(sway : String = "sway") : Bool
      !Process.find_executable(sway).nil?
    end

    # Opens a session, yields it and closes it afterwards.
    def self.open(output_width : Int32 = 1280, output_height : Int32 = 800, *, layout : String = "us",
                  variant : String = "", visible : Bool = false, sway : String = "sway",
                  timeout : Time::Span = 5.seconds, cursor : Bool = true, & : Nested ->)
      session = new(output_width, output_height, layout: layout, variant: variant, visible: visible, sway: sway,
        timeout: timeout, cursor: cursor)
      begin
        yield session
      ensure
        session.close
      end
    end

    # Starts sway on one output of *output_width* × *output_height* pixels
    # and connects a keyboard with the xkb *layout* and *variant*.
    #
    # The output is headless, or with *visible* a window in the current
    # Wayland session to watch the test in; the session's own keyboard and
    # mouse do not reach the programs inside.
    #
    # With *cursor* false the pointer is invisible, so screenshots never show
    # it: sway and the programs that draw their own pointer get a blank
    # cursor theme.
    #
    # Call `#close` when done, or use `.open`: the compositor runs until then.
    # Raises `Error` when sway is missing, fails or does not start within
    # *timeout*, or when *visible* is set outside a Wayland session, and
    # `ArgumentError` for an unknown layout or a bad size.
    def initialize(@output_width : Int32 = 1280, @output_height : Int32 = 800, *, layout : String = "us",
                   variant : String = "", visible : Bool = false, sway : String = "sway",
                   timeout : Time::Span = 5.seconds, cursor : Bool = true)
      raise ArgumentError.new("output size must be positive") unless output_width > 0 && output_height > 0
      executable = Process.find_executable(sway) || raise Error.new("#{sway} is not installed")
      host = ENV["WAYLAND_DISPLAY"]?.presence if visible
      raise Error.new("a visible session needs a Wayland session to show in") if visible && !host
      keymap = Keymap.new(layout, variant)
      @dir = File.tempname("poltergeist")
      Dir.mkdir(@dir, 0o700)
      @runtime = @dir unless ENV["XDG_RUNTIME_DIR"]?.presence
      display_file = File.join(@dir, "display")
      log = File.join(@dir, "log")
      @cursors = Nested.blank_cursors(@dir) unless cursor
      File.write(File.join(@dir, "config"), String.build { |io| Nested.config(io, output_width, output_height, visible, display_file, !cursor) })
      env = {
        "XDG_RUNTIME_DIR"         => @runtime || ENV["XDG_RUNTIME_DIR"]?,
        "XCURSOR_PATH"            => @cursors || ENV["XCURSOR_PATH"]?,
        "WLR_BACKENDS"            => visible ? "wayland" : "headless",
        "WLR_LIBINPUT_NO_DEVICES" => "1",
        "WLR_RENDERER"            => "pixman",
        "SWAYSOCK"                => File.join(@dir, "sock"),
        "WAYLAND_DISPLAY"         => host,
        "DISPLAY"                 => nil,
      }
      @process = File.open(log, "w") do |io|
        Process.new(executable, ["-c", File.join(@dir, "config")], env: env, output: io, error: io)
      end
      @display, @sway, @client, @keyboard, @pointer, @input_method = begin
        display = Nested.wait_for_display(@process, display_file, log, timeout)
        @runtime.try { |dir| display = File.join(dir, display) }
        client = Client.new(display)
        seat = client.bind(Wayland::Protocol::WlSeat)
        keyboard = VirtualKeyboard.new(client, seat, keymap)
        pointer = VirtualPointer.new(client, seat, {output_width, output_height})
        input_method = InputMethod.new(client)
        {display, Sway.new(File.join(@dir, "sock")), client, keyboard.as(Keyboard), pointer.as(Pointer), input_method}
      rescue ex
        client.try &.close
        Nested.stop(@process, @dir)
        raise ex
      end
    end

    protected def self.config(io : IO, width : Int32, height : Int32, visible : Bool, display_file : String,
                              blank : Bool = false) : Nil
      io << "output * resolution " << width << 'x' << height << " position 0 0\n"
      io << "seat * xcursor_theme " << BLANK_THEME << " 24\n" if blank
      io << "default_border none\nfocus_follows_mouse no\nxwayland disable\n"
      # the host's devices get a seat of their own, so they cannot disturb the test
      io << "seat host attach 0:0:wayland-pointer-seat0\nseat host attach 0:0:wayland-keyboard-seat0\n" if visible
      io << "exec sh -c 'echo $WAYLAND_DISPLAY > " << display_file << "'\n"
    end

    # Writes a cursor theme whose every cursor is one transparent pixel
    # under *dir* and returns its search path.
    protected def self.blank_cursors(dir : String) : String
      root = File.join(dir, "icons")
      theme = File.join(root, BLANK_THEME)
      cursors = File.join(theme, "cursors")
      Dir.mkdir_p(cursors)
      File.write(File.join(theme, "index.theme"), "[Icon Theme]\nName=#{BLANK_THEME}\n")
      image = IO::Memory.new
      # Xcursor file: header, one table entry, one 1x1 image chunk
      {0x72756358_u32, 16_u32, 0x10000_u32, 1_u32,
       0xfffd0002_u32, 24_u32, 28_u32,
       36_u32, 0xfffd0002_u32, 24_u32, 1_u32, 1_u32, 1_u32, 0_u32, 0_u32, 0_u32, 0_u32}.each do |word|
        image.write_bytes(word, IO::ByteFormat::LittleEndian)
      end
      CURSOR_NAMES.each { |name| File.write(File.join(cursors, name), image.to_slice) }
      root
    end

    protected def self.wait_for_display(process : Process, path : String, log : String, timeout : Time::Span) : String
      deadline = Time.instant + timeout
      loop do
        if File.exists?(path) && !(name = File.read(path).strip).empty?
          return name
        end
        if process.terminated?
          raise Error.new("sway exited during start-up:\n#{tail(log)}")
        end
        if Time.instant > deadline
          raise Error.new("sway did not start within #{timeout}:\n#{tail(log)}")
        end
        sleep 20.milliseconds
      end
    end

    private def self.tail(path : String) : String
      File.read_lines(path).last(20).join('\n')
    rescue File::Error
      ""
    end

    # Returns the output width in logical pixels.
    def width : Int32
      (@output_width / @scale).round.to_i
    end

    # Returns the output height in logical pixels.
    def height : Int32
      (@output_height / @scale).round.to_i
    end

    # Sets the output scale; windows get the new scale and a logical size
    # of the output size divided by *scale*.
    def scale=(scale : Float64) : Float64
      raise ArgumentError.new("scale must be positive") unless scale > 0
      command("output * scale #{scale}")
      @scale = scale
      @pointer.as(VirtualPointer).extent = {width, height}
      scale
    end

    # Switches the keyboard to the xkb *layout* and *variant*, releasing
    # every key; windows get the new keymap.
    #
    # Raises `ArgumentError` for an unknown layout.
    def layout(layout : String, variant : String = "") : Nil
      @keyboard.as(VirtualKeyboard).keymap = Keymap.new(layout, variant)
    end

    # Returns the environment a program needs to connect to the session.
    def env : Hash(String, String)
      env = {"WAYLAND_DISPLAY" => @display, "SWAYSOCK" => File.join(@dir, "sock")}
      @runtime.try { |dir| env["XDG_RUNTIME_DIR"] = dir }
      @cursors.try do |path|
        env["XCURSOR_PATH"] = path
        env["XCURSOR_THEME"] = BLANK_THEME
      end
      env
    end

    # Points this process at the session: sets `WAYLAND_DISPLAY` and
    # `SWAYSOCK` so that windows opened afterwards appear in it.
    def export : Nil
      env.each { |key, value| ENV[key] = value }
    end

    # Runs the sway *command*, such as `"floating enable"`.
    #
    # Raises `Error` when sway refuses it.
    def command(command : String) : Nil
      @sway.command(command)
    end

    # Returns the room docks keep other windows off on the output:
    # `{top, right, bottom, left}` logical pixels.
    def reserved : {Int32, Int32, Int32, Int32}
      @sway.reserved
    end

    # Returns the windows on the output, floating ones included.
    def windows : Array(Window)
      @sway.windows
    end

    # Returns the seat's clipboard.
    def clipboard : Clipboard
      @clipboard ||= Clipboard.new(data_control, primary: false)
    end

    # Returns the seat's primary selection, pasted with the middle button.
    def primary_selection : Clipboard
      @primary_selection ||= Clipboard.new(data_control, primary: true)
    end

    # Returns a picture of the output as it is now.
    #
    # Raises `Error` when the session is closed.
    def screenshot(timeout : Time::Span = 2.seconds) : Screenshot
      raise Error.new("the session is closed") if @closed
      (@screencopy ||= Screencopy.new(@client)).take(timeout)
    end

    # :nodoc:
    # Returns the process id of the compositor.
    def pid : Int64
      @process.pid.to_i64
    end

    # :nodoc:
    # Returns the folder the session keeps its files in.
    getter dir : String

    # :nodoc:
    # Returns when the output last changed, or this was first called; nil
    # when sway does not tell.
    def changed_at : Time::Instant?
      raise Error.new("the session is closed") if @closed
      (@changes ||= ChangeWatch.new(agent)).changed_at
    end

    # Starts dragging *data*, keyed by MIME type, from (*x*, *y*) in logical
    # pixels, allowing *actions*; *text* and *paths* add `text/plain` and
    # `text/uri-list` entries.
    #
    # Raises `Error` when the compositor does not start the drag.
    def drag(x : Number, y : Number, *, text : String? = nil, paths : Enumerable(Path | String)? = nil,
             data : Hash(String, Bytes) = {} of String => Bytes,
             actions : Drag::Actions = Drag::Actions::Copy | Drag::Actions::Move) : Drag
      data = data.dup
      if text
        Clipboard::TEXT_MIMES.each { |mime| data[mime] ||= text.to_slice }
      end
      if paths
        data["text/uri-list"] ||= paths.join { |path| "file://#{URI.encode_path(File.expand_path(path.to_s))}\r\n" }.to_slice
      end
      raise ArgumentError.new("a drag needs data") if data.empty?
      overlay = Overlay.new(agent)
      begin
        overlay.press(@pointer, x, y)
      rescue ex
        agent.lock { overlay.close }
        raise ex
      end
      Drag.new(agent, overlay, @pointer, data, actions)
    end

    private def agent : Agent
      @agent ||= Agent.new(@display)
    end

    private def data_control : WlrDataControl
      @data_control ||= WlrDataControl.new(agent)
    end

    def closed? : Bool
      @closed
    end

    # Releases held keys and buttons and stops the compositor.
    def close : Nil
      return if @closed
      begin
        @keyboard.release_all
        @pointer.release_all
      rescue Error
      end
      @agent.try &.close
      @client.close
      @closed = true
      Nested.stop(@process, @dir)
    end

    # :nodoc:
    # Stops the compositor as the process ends, leaving the connection to it
    # alone: another fiber may be in the middle of using it, and gets errors.
    def abandon : Nil
      return if @closed
      @closed = true
      Nested.stop(@process, @dir)
    end

    protected def self.stop(process : Process, dir : String) : Nil
      unless process.terminated?
        process.terminate
        process.wait
      end
      FileUtils.rm_rf(dir)
    end
  end
end
