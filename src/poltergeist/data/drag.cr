module Poltergeist
  # A drag-and-drop the session started, carrying data into the program
  # under test the way a file manager does.
  #
  # The drag starts from an invisible surface over the whole screen, so the
  # program sees the pointer leave before the drag enters. The pointer's
  # left button stays held until `#drop` or `#cancel`.
  #
  # ```
  # drag = session.drag(10, 10, paths: ["/tmp/a.txt"])
  # drag.move_to(200, 150)
  # drag.drop
  # drag.wait { window.wait_events(10.milliseconds) } # => true once the program finished
  # drag.action                                       # => Poltergeist::Drag::Actions::Copy
  # ```
  class Drag
    # What the drop may do with the data.
    @[Flags]
    enum Actions : UInt32
      Copy = 1
      Move = 2
      Ask  = 4
    end

    @source : Wayland::WlDataSource
    @target : String?
    @action = Actions::None
    @dropped = false
    @finished = false
    @cancelled = false
    @released = false

    protected def initialize(@agent : Agent, @overlay : Overlay, @pointer : Pointer, data : Hash(String, Bytes),
                             actions : Actions)
      @source = @agent.lock do
        source = @overlay.manager.create_data_source
        data.each_key { |mime| source.offer(mime) }
        source.set_actions(actions.value) if source.version >= 3
        source.on_event { |opcode, args| event(opcode, args, data) }
        @overlay.start(source)
        source
      end
      @agent.sync
    end

    private def event(opcode : UInt32, args : Wayland::Args, data : Hash(String, Bytes)) : Nil
      case opcode
      when Wayland::WlDataSource::ON_TARGET
        @target = Wayland.string(args, 0)
      when Wayland::WlDataSource::ON_SEND
        fd = args[1].h
        if bytes = data[Wayland.string(args, 0) || ""]?
          Fd.send(fd, bytes)
        else
          LibC.close(fd)
        end
      when Wayland::WlDataSource::ON_ACTION
        @action = Actions.new(args[0].u)
      when Wayland::WlDataSource::ON_DND_DROP_PERFORMED
        @dropped = true
      when Wayland::WlDataSource::ON_DND_FINISHED
        @finished = true
        finish
      when Wayland::WlDataSource::ON_CANCELLED
        @cancelled = true
        finish
      end
    end

    private def finish : Nil
      @source.destroy
      @overlay.close
    end

    # Moves the drag to (*x*, *y*) in logical pixels.
    def move_to(x : Number, y : Number) : Nil
      @pointer.move_to(x, y)
      @agent.sync
    end

    # Releases the button, dropping the data where the drag is.
    def drop : Nil
      release
    end

    # Ends the drag without dropping.
    def cancel : Nil
      @agent.lock { finish } unless done?
      release
    end

    private def release : Nil
      return if @released
      @released = true
      @pointer.release(Button::Left)
      @agent.sync
    end

    # Waits until the drag finished or was cancelled, running *pump* in
    # between; returns false after *timeout*.
    def wait(timeout : Time::Span = 2.seconds) : Bool
      @agent.await(timeout, nil) { @finished || @cancelled }
    end

    # :ditto:
    def wait(timeout : Time::Span = 2.seconds, &pump : ->) : Bool
      @agent.await(timeout, pump) { @finished || @cancelled }
    end

    # Returns the MIME type the program under the drag accepts, or nil.
    def target : String?
      @agent.lock { @target }
    end

    # Returns the action the compositor chose from what both sides allow.
    def action : Actions
      @agent.lock { @action }
    end

    # Returns whether the drop happened over a program that accepted it.
    def dropped? : Bool
      @agent.lock { @dropped }
    end

    # Returns whether the program read the drop and finished it.
    def finished? : Bool
      @agent.lock { @finished }
    end

    # Returns whether the drag ended without a drop.
    def cancelled? : Bool
      @agent.lock { @cancelled }
    end

    private def done? : Bool
      @finished || @cancelled
    end
  end

  # An invisible layer surface over the whole output that takes one button
  # press, so the agent connection has the serial a drag needs.
  private class Overlay
    getter manager : Wayland::WlDataDeviceManager
    @compositor : Wayland::WlCompositor
    @device : Wayland::WlDataDevice
    @pointer : Wayland::WlPointer
    @surface : Wayland::WlSurface
    @layer : Wayland::ZwlrLayerSurfaceV1
    @pool : Wayland::WlShmPool?
    @buffer : Wayland::WlBuffer?
    @configure : {UInt32, UInt32, UInt32}?
    @entered = false
    @serial : UInt32?
    @closed = false

    def initialize(@agent : Agent)
      @manager, @compositor, @device, @pointer, @surface, @layer = @agent.lock do
        client = @agent.client
        seat = client.bind(Wayland::WlSeat)
        manager = client.bind(Wayland::WlDataDeviceManager)
        compositor = client.bind(Wayland::WlCompositor)
        pointer = seat.get_pointer
        surface = compositor.create_surface
        layer = client.bind(Wayland::ZwlrLayerShellV1).get_layer_surface(surface, nil, 3_u32, "poltergeist")
        layer.set_anchor(15_u32)
        layer.set_size(0_u32, 0_u32)
        layer.set_exclusive_zone(-1)
        layer.set_keyboard_interactivity(0_u32)
        surface.commit
        {manager, compositor, manager.get_data_device(seat), pointer, surface, layer}
      end
      @agent.lock do
        @pointer.on_event { |opcode, args| pointer_event(opcode, args) }
        @layer.on_event do |opcode, args|
          @configure = {args[0].u, args[1].u, args[2].u} if opcode == Wayland::ZwlrLayerSurfaceV1::ON_CONFIGURE
        end
      end
      raise Error.new("the compositor did not configure the drag surface") unless @agent.await(2.seconds, nil) { !@configure.nil? }
      @agent.lock { @configure.try { |configure| show(*configure) } }
      @agent.sync
    end

    private def pointer_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::WlPointer::ON_ENTER
        @entered = args[1].o == @surface.to_unsafe
      when Wayland::WlPointer::ON_LEAVE
        @entered = false
      when Wayland::WlPointer::ON_BUTTON
        @serial = args[0].u if args[3].u == 1 && @entered
      end
    end

    # Maps the surface with a transparent buffer of the configured size.
    private def show(serial : UInt32, width : UInt32, height : UInt32) : Nil
      @layer.ack_configure(serial)
      stride = width.to_i32 * 4
      size = stride * height.to_i32
      fd = Fd.memory("poltergeist-drag", size)
      begin
        pool = @agent.client.bind(Wayland::WlShm).create_pool(fd, size)
      ensure
        LibC.close(fd)
      end
      @pool = pool
      @buffer = buffer = pool.create_buffer(0, width.to_i32, height.to_i32, stride, 0_u32)
      @surface.attach(buffer, 0, 0)
      @surface.damage_buffer(0, 0, width.to_i32, height.to_i32)
      @surface.commit
    end

    # Presses the left button at (*x*, *y*) over the surface.
    def press(pointer : Pointer, x : Number, y : Number) : Nil
      pointer.move_to(x, y)
      raise Error.new("the drag surface did not get the pointer") unless @agent.await(2.seconds, nil) { @entered }
      pointer.press(Button::Left)
      return if @agent.await(2.seconds, nil) { !@serial.nil? }
      pointer.release(Button::Left)
      raise Error.new("the drag surface did not get the button press")
    end

    # Starts dragging *source* and lets the pointer through to what is
    # under the surface.
    def start(source : Wayland::WlDataSource) : Nil
      serial = @serial || raise Error.new("the drag has no button press")
      @device.start_drag(source, @surface, nil, serial)
      region = @compositor.create_region
      @surface.set_input_region(region)
      @surface.commit
      region.destroy
    end

    def close : Nil
      return if @closed
      @closed = true
      @layer.destroy
      @surface.destroy
      @buffer.try &.destroy
      @pool.try &.destroy
      @pointer.release
      @device.release
    end
  end
end
