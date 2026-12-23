module Poltergeist
  # A second connection to the compositor, dispatched on a thread of its
  # own, so that it can serve clipboard and drag data while the program
  # under test blocks the main thread reading them.
  #
  # Event handlers run on the agent thread with the lock held; the main
  # thread takes the lock around every request it makes on this connection.
  private class Agent
    getter client : Client
    @lock = Thread::Mutex.new
    @closing = false
    @failed = false
    @thread : Thread?
    @wake_read : Int32
    @wake_write : Int32

    def initialize(display : String)
      @client = Client.new(display)
      @wake_read, @wake_write = Fd.pipe
      @thread = Thread.new("poltergeist") { run }
    end

    # Runs the block with the lock held, then sends its requests.
    def lock(& : -> T) : T forall T
      result = @lock.synchronize do
        raise Error.new("the compositor closed the connection") if @failed
        yield
      end
      @client.flush
      result
    end

    # Waits until the block returns true, running *pump* in between;
    # returns false after *timeout*.
    def await(timeout : Time::Span, pump : Proc(Nil)?, & : -> Bool) : Bool
      deadline = Time.instant + timeout
      loop do
        return true if lock { yield }
        return false if Time.instant > deadline
        if pump
          pump.call
        else
          sleep 1.millisecond
        end
      end
    end

    # Waits until the compositor has handled every request sent so far.
    def sync(timeout : Time::Span = 2.seconds, pump : Proc(Nil)? = nil) : Nil
      done = false
      callback = lock do
        Wayland::WlDisplay.new(@client.to_unsafe).sync.on_event { done = true }
      end
      raise Error.new("the compositor did not answer within #{timeout}") unless await(timeout, pump) { done }
    ensure
      lock { callback.try &.destroy } unless @failed
    end

    # Passes the write end of a new pipe to the block, which asks a data
    # source to fill it (returning false when there is none), and reads
    # the pipe.
    def receive(timeout : Time::Span, pump : Proc(Nil)?, & : Int32 -> Bool) : Bytes?
      read, write = Fd.pipe
      begin
        requested = lock { yield write }
      ensure
        LibC.close(write)
      end
      return LibC.close(read).try { nil } unless requested
      Fd.receive(read, timeout, pump)
    end

    private def run : Nil
      display = @client.to_unsafe
      until @lock.synchronize { @closing || @failed }
        until Wayland::LibWayland.wl_display_prepare_read(display) == 0
          dispatch(display)
        end
        Wayland::LibWayland.wl_display_flush(display)
        fds = StaticArray[LibSys::PollFd.new(fd: @client.fd, events: LibSys::POLLIN),
          LibSys::PollFd.new(fd: @wake_read, events: LibSys::POLLIN)]
        ready = LibSys.ppoll(fds.to_unsafe, 2, ::Pointer(LibC::Timespec).null, ::Pointer(Void).null)
        if ready > 0 && fds[0].revents != 0
          fail if Wayland::LibWayland.wl_display_read_events(display) < 0
        else
          Wayland::LibWayland.wl_display_cancel_read(display)
        end
        dispatch(display)
      end
    end

    private def dispatch(display : Void*) : Nil
      @lock.synchronize do
        fail if !@failed && Wayland::LibWayland.wl_display_dispatch_pending(display) < 0
      end
    end

    private def fail : Nil
      @failed = true
    end

    # Stops the thread and disconnects.
    def close : Nil
      return unless thread = @thread
      @thread = nil
      @lock.synchronize { @closing = true }
      LibC.write(@wake_write, "x", 1)
      thread.join
      LibC.close(@wake_read)
      LibC.close(@wake_write)
      @client.close
    end
  end
end
