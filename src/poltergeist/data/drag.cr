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

    @source : Wayland::Protocol::WlDataSource
    @target : String?
    @action = Actions::None
    @dropped = false
    @finished = false
    @cancelled = false
    @released = false

    protected def initialize(@agent : Agent, @overlay : Overlay, @pointer : Pointer, data : Hash(String, Bytes),
                             actions : Actions)
      @source = @agent.lock do
        source = @overlay.manager.create_data_source(@agent.client.queue) do |_, proxy, event|
          handle(proxy, event, data)
        end
        data.each_key { |mime| source.offer(mime) }
        source.set_actions(Wayland::Protocol::WlDataDeviceManager::DndAction.new(actions.value)) if source.version >= 3
        @overlay.start(source)
        source
      end
      @agent.sync
    end

    private def handle(source : Wayland::Protocol::WlDataSource, event : Wayland::Protocol::WlDataSource::Event,
                       data : Hash(String, Bytes)) : Nil
      case event
      when Wayland::Protocol::WlDataSource::Event::Target
        @target = event.mime_type
      when Wayland::Protocol::WlDataSource::Event::Send
        Fd.answer(event.fd, data[event.mime_type]?)
      when Wayland::Protocol::WlDataSource::Event::Action
        @action = Actions.new(event.dnd_action.raw)
      when Wayland::Protocol::WlDataSource::Event::DndDropPerformed
        @dropped = true
      when Wayland::Protocol::WlDataSource::Event::DndFinished
        @finished = true
        finish(source)
      when Wayland::Protocol::WlDataSource::Event::Cancelled
        @cancelled = true
        finish(source)
      end
    end

    private def finish(source : Wayland::Protocol::WlDataSource) : Nil
      source.destroy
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
      @agent.lock { finish(@source) } unless done?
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
    getter manager : Wayland::Protocol::WlDataDeviceManager
    @compositor : Wayland::Protocol::WlCompositor
    @device : Wayland::Protocol::WlDataDevice
    @pointer : Wayland::Protocol::WlPointer
    @surface : Wayland::Protocol::WlSurface
    @layer : Wayland::Protocol::ZwlrLayerSurfaceV1
    @pool : Wayland::Protocol::WlShmPool?
    @buffer : Wayland::Protocol::WlBuffer?
    @configure : {UInt32, UInt32, UInt32}?
    @entered = false
    @serial : UInt32?
    @closed = false

    def initialize(@agent : Agent)
      @manager, @compositor, @device, @pointer, @surface, @layer = @agent.lock do
        client = @agent.client
        seat = client.bind(Wayland::Protocol::WlSeat)
        manager = client.bind(Wayland::Protocol::WlDataDeviceManager)
        compositor = client.bind(Wayland::Protocol::WlCompositor)
        surface = compositor.create_surface(Wayland::NoopData.new)
        pointer = seat.get_pointer(client.queue) { |_, _, event| pointer_event(event, surface) }
        layer = client.bind(Wayland::Protocol::ZwlrLayerShellV1).get_layer_surface(surface, nil,
          Wayland::Protocol::ZwlrLayerShellV1::Layer::Overlay, "poltergeist", client.queue) do |_, _, event|
          if event.is_a?(Wayland::Protocol::ZwlrLayerSurfaceV1::Event::Configure)
            @configure = {event.serial, event.width, event.height}
          end
        end
        layer.set_anchor(Wayland::Protocol::ZwlrLayerSurfaceV1::Anchor.new(15_u32))
        layer.set_size(0_u32, 0_u32)
        layer.set_exclusive_zone(-1)
        layer.set_keyboard_interactivity(Wayland::Protocol::ZwlrLayerSurfaceV1::KeyboardInteractivity::None)
        surface.commit
        # A drag over the surface announces offers, which nothing here reads.
        ignore = ->(_opcode : UInt16, _queue : Wayland::QueueHandle(Client)) { Wayland::NoopData.new.as(Wayland::ObjectData) }
        device = manager.get_data_device(seat, client.queue, child_factory: ignore) { }
        {manager, compositor, device, pointer, surface, layer}
      end
      raise Error.new("the compositor did not configure the drag surface") unless @agent.await(2.seconds, nil) { !@configure.nil? }
      @agent.lock { @configure.try { |configure| show(*configure) } }
      @agent.sync
    end

    private def pointer_event(event : Wayland::Protocol::WlPointer::Event, surface : Wayland::Protocol::WlSurface) : Nil
      case event
      when Wayland::Protocol::WlPointer::Event::Enter
        @entered = event.surface == surface
      when Wayland::Protocol::WlPointer::Event::Leave
        @entered = false
      when Wayland::Protocol::WlPointer::Event::Button
        @serial = event.serial if event.state.raw == 1 && @entered
      end
    end

    # Maps the surface with a transparent buffer of the configured size.
    private def show(serial : UInt32, width : UInt32, height : UInt32) : Nil
      @layer.ack_configure(serial)
      stride = width.to_i32 * 4
      size = stride * height.to_i32
      fd = Fd.memory("poltergeist-drag", size)
      begin
        pool = @agent.client.bind(Wayland::Protocol::WlShm).create_pool(fd, size, Wayland::NoopData.new)
      ensure
        LibC.close(fd)
      end
      @pool = pool
      @buffer = buffer = pool.create_buffer(0, width.to_i32, height.to_i32, stride,
        Wayland::Protocol::WlShm::Format::Argb8888, Wayland::NoopData.new)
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
    def start(source : Wayland::Protocol::WlDataSource) : Nil
      serial = @serial || raise Error.new("the drag has no button press")
      @device.start_drag(source, @surface, nil, serial)
      region = @compositor.create_region(Wayland::NoopData.new)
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
