module Poltergeist
  # File descriptor plumbing for the data the compositor passes around.
  private module Fd
    # Waits until *fd* has *events* or *timeout* passes; returns whether it does.
    def self.wait(fd : Int32, events : Int16, timeout : Time::Span) : Bool
      poll = LibSys::PollFd.new(fd: fd, events: events)
      span = LibC::Timespec.new(tv_sec: timeout.to_i, tv_nsec: timeout.nanoseconds)
      loop do
        result = LibSys.ppoll(pointerof(poll), 1, pointerof(span), ::Pointer(Void).null)
        return result > 0 if result >= 0
        raise Error.new("poll failed: #{Errno.value.message}") unless Errno.value == Errno::EINTR
      end
    end

    # Returns a close-on-exec pipe as {read end, write end}.
    def self.pipe : {Int32, Int32}
      fds = uninitialized Int32[2]
      raise Error.new("cannot create a pipe: #{Errno.value.message}") if LibC.pipe2(fds, LibC::O_CLOEXEC) != 0
      {fds[0], fds[1]}
    end

    # Returns a memory file of *size* bytes.
    def self.memory(name : String, size : Int) : Int32
      fd = LibSys.memfd_create(name, LibSys::MFD_CLOEXEC)
      raise Error.new("cannot create a memory file: #{Errno.value.message}") if fd < 0
      if LibC.ftruncate(fd, size) != 0
        LibC.close(fd)
        raise Error.new("cannot size a memory file: #{Errno.value.message}")
      end
      fd
    end

    # Writes *bytes* to *fd* and closes it; gives up when the reader stalls
    # for *timeout*.
    def self.send(fd : Int32, bytes : Bytes, timeout : Time::Span = 2.seconds) : Nil
      LibC.fcntl(fd, LibC::F_SETFL, LibC.fcntl(fd, LibC::F_GETFL) | LibC::O_NONBLOCK)
      until bytes.empty?
        written = LibC.write(fd, bytes, bytes.size)
        if written >= 0
          bytes += written
        elsif Errno.value.in?(Errno::EAGAIN, Errno::EINTR)
          break unless wait(fd, LibSys::POLLOUT, timeout)
        else
          break
        end
      end
    ensure
      LibC.close(fd)
    end

    # Sends *bytes* to *file*, which a program gave for them, and closes it;
    # nil only closes it.
    def self.answer(file : IO::FileDescriptor, bytes : Bytes?) : Nil
      # The descriptor is closed here, so the IO must not close a reused one.
      file.close_on_finalize = false
      bytes ? send(file.fd, bytes) : LibC.close(file.fd)
    end

    # Reads *fd* to its end and closes it, running *pump* while it waits;
    # returns nil after *timeout*.
    def self.receive(fd : Int32, timeout : Time::Span, pump : Proc(Nil)?) : Bytes?
      io = IO::Memory.new
      buffer = Bytes.new(65536)
      deadline = Time.instant + timeout
      loop do
        return if Time.instant > deadline
        if wait(fd, LibSys::POLLIN, 10.milliseconds)
          count = LibC.read(fd, buffer, buffer.size)
          return io.to_slice if count == 0
          next if count < 0 && Errno.value == Errno::EINTR
          return if count < 0
          io.write(buffer[0, count])
        else
          pump.try &.call
        end
      end
    ensure
      LibC.close(fd)
    end
  end
end
