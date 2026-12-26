module Poltergeist
  # A second connection to the compositor, dispatched on a thread of its
  # own, so that it can serve clipboard and drag data while the program
  # under test blocks the main thread reading them.
  #
  # Event handlers run on the agent thread with the lock held; the main
  # thread takes the lock around every request it makes on this connection.
  # Only waiting for the socket happens outside the lock.
  private class Agent
    getter client : Client
    @lock = Mutex.new
    @closing = false
    @failed = false
    @thread : Fiber::ExecutionContext::Isolated?
    @wake_read : Int32
    @wake_write : Int32

    def initialize(display : String)
      @client = Client.new(display)
      @wake_read, @wake_write = Fd.pipe
      # Not a plain Thread: only a fiber can wait for the locks in wayland.
      @thread = Fiber::ExecutionContext::Isolated.new("poltergeist") { run }
    end

    # Runs the block with the lock held, then sends its requests.
    def lock(& : -> T) : T forall T
      @lock.synchronize do
        raise Error.new("the compositor closed the connection") if @failed
        result = yield
        @client.flush
        result
      end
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
      lock do
        @client.display.sync(@client.queue) { |_, _, _, _, _, _| done = true }
      end
      raise Error.new("the compositor did not answer within #{timeout}") unless await(timeout, pump) { done }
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
      while guard = prepare
        fds = StaticArray[LibSys::PollFd.new(fd: @client.fd, events: LibSys::POLLIN),
          LibSys::PollFd.new(fd: @wake_read, events: LibSys::POLLIN)]
        ready = LibSys.ppoll(fds.to_unsafe, 2, ::Pointer(LibC::Timespec).null, ::Pointer(Void).null)
        receive_events(guard, ready > 0 && fds[0].revents != 0)
      end
    end

    # Dispatches what has arrived and starts the next read; returns nil when
    # the thread is to end.
    private def prepare : Wayland::ReadEventsGuard?
      guarded do
        until @closing || @failed
          @client.flush
          if guard = @client.prepare_read
            return guard
          end
          @client.dispatch
        end
      end
      nil
    end

    private def receive_events(guard : Wayland::ReadEventsGuard, readable : Bool) : Nil
      guarded do
        readable ? guard.read : guard.close
        @client.dispatch
      end
    end

    # Runs the block with the lock held. An error ends the connection, since
    # nothing on this thread could handle it.
    private def guarded(&) : Nil
      @lock.synchronize do
        begin
          yield
        rescue
          @failed = true
        end
      end
    end

    # Stops the thread and disconnects.
    def close : Nil
      return unless thread = @thread
      @thread = nil
      @lock.synchronize { @closing = true }
      LibC.write(@wake_write, "x", 1)
      thread.wait
      LibC.close(@wake_read)
      LibC.close(@wake_write)
      @client.close
    end
  end
end
