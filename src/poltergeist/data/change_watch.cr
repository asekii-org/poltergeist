module Poltergeist
  # Follows when the session's output last changed, through screencopy
  # frames that the compositor completes only once something was drawn.
  #
  # A frame of one pixel is enough: it waits for a change anywhere on the
  # output.
  private class ChangeWatch
    private alias Frame = Wayland::Protocol::ZwlrScreencopyFrameV1

    # Copies that may fail in a row, as when the output changes its mode,
    # before this gives up.
    private FAILURES = 10

    @manager : Wayland::Protocol::ZwlrScreencopyManagerV1
    @shm : Wayland::Protocol::WlShm
    @output : Wayland::Protocol::WlOutput
    @buffer : Wayland::Protocol::WlBuffer?
    # The format, width, height and stride of the buffer.
    @layout : {UInt32, UInt32, UInt32, UInt32}?
    @changed : Time::Instant
    @failures = 0

    # Watches on the connection and thread of *agent*.
    def initialize(@agent : Agent)
      @changed = Time.instant
      client = @agent.client
      @manager, @shm, @output = @agent.lock do
        {client.bind(Wayland::Protocol::ZwlrScreencopyManagerV1), client.bind(Wayland::Protocol::WlShm),
         client.bind(Wayland::Protocol::WlOutput)}
      end
      @agent.lock { arm }
    end

    # Returns when the output last changed, or began to be watched; nil
    # when the compositor does not tell.
    def changed_at : Time::Instant?
      @agent.sync
      @agent.lock { @changed if @failures < FAILURES }
    end

    # Asks for the next change. Runs with the agent's lock held.
    private def arm : Nil
      copying = false
      @manager.capture_output_region(0, @output, 0, 0, 1, 1, @agent.client.queue) do |_, frame, event|
        case event
        when Frame::Event::Buffer
          unless copying
            copying = true
            frame.copy_with_damage(buffer({event.format.raw, event.width, event.height, event.stride}))
          end
        when Frame::Event::Ready
          @failures = 0
          renew(frame)
        when Frame::Event::Failed
          @failures += 1
          renew(frame)
        end
      end
    end

    private def renew(frame : Frame) : Nil
      @changed = Time.instant
      frame.destroy
      arm if @failures < FAILURES
    end

    # Returns a buffer of *layout*, the last one while that stays the same.
    private def buffer(layout : {UInt32, UInt32, UInt32, UInt32}) : Wayland::Protocol::WlBuffer
      if (current = @buffer) && @layout == layout
        return current
      end
      @buffer.try(&.destroy)
      format, width, height, stride = layout
      size = (stride * height).to_i32
      fd = Fd.memory("poltergeist-changes", size)
      begin
        pool = @shm.create_pool(fd, size, Wayland::NoopData.new)
        @layout = layout
        @buffer = pool.create_buffer(0, width.to_i32, height.to_i32, stride.to_i32,
          Wayland::Protocol::WlShm::Format.from_value(format), Wayland::NoopData.new).tap { pool.destroy }
      ensure
        # the request holds the number, not a copy of the descriptor
        @agent.client.flush
        LibC.close(fd)
      end
    end
  end
end
