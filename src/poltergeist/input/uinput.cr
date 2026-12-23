module Poltergeist
  # Raised by input calls on a `Live` session after the stop key was
  # pressed on a real keyboard.
  class Stopped < Error
  end

  # :nodoc:
  # A kernel input device made through /dev/uinput. Events written to it
  # reach the compositor like those of real hardware.
  class Uinput
    alias Axis = {UInt16, Int32, Int32, Int32}

    # Bus type of virtual devices, from linux/input.h.
    BUS_VIRTUAL = 0x06_u16

    getter name : String
    @fd : Int32
    @destroyed = false
    @event_path : String?

    # Creates a device named *name* that reports *keys*, relative axes
    # *rels*, absolute axes *abs* as `{code, minimum, maximum, resolution}`
    # and input properties *props*.
    def initialize(@name : String, *, keys : Enumerable(UInt16) = [] of UInt16,
                   rels : Enumerable(UInt16) = [] of UInt16, abs : Enumerable(Axis) = [] of Axis,
                   props : Enumerable(UInt16) = [] of UInt16)
      @fd = LibC.open("/dev/uinput", LibC::O_WRONLY | LibC::O_NONBLOCK | LibC::O_CLOEXEC)
      if @fd < 0
        raise Error.new("cannot open /dev/uinput (#{Errno.value.message}); the user needs to be in its group, usually input")
      end
      begin
        configure(LibSys::UI_SET_KEYBIT, LibSys::EV_KEY, keys)
        configure(LibSys::UI_SET_RELBIT, LibSys::EV_REL, rels)
        configure(LibSys::UI_SET_ABSBIT, LibSys::EV_ABS, abs.map(&.[0]))
        props.each { |prop| control(LibSys::UI_SET_PROPBIT, prop.to_i32) }
        abs.each do |code, minimum, maximum, resolution|
          setup = LibSys::UinputAbsSetup.new(code: code, absinfo: LibSys::AbsInfo.new(minimum: minimum,
            maximum: maximum, resolution: resolution))
          control(LibSys::UI_ABS_SETUP, pointerof(setup))
        end
        setup = LibSys::UinputSetup.new(id: LibSys::InputId.new(bustype: BUS_VIRTUAL, vendor: 0x1209_u16,
          product: 0x0001_u16, version: 1_u16))
        @name.to_slice[0, Math.min(@name.bytesize, 79)].copy_to(setup.name.to_unsafe, Math.min(@name.bytesize, 79))
        control(LibSys::UI_DEV_SETUP, pointerof(setup))
        control(LibSys::UI_DEV_CREATE)
      rescue ex
        LibC.close(@fd)
        raise ex
      end
    end

    private def configure(request : UInt64, type : UInt16, codes : Enumerable(UInt16)) : Nil
      return if codes.empty?
      control(LibSys::UI_SET_EVBIT, type.to_i32)
      codes.each { |code| control(request, code.to_i32) }
    end

    private def control(request : UInt64, *args) : Nil
      return unless LibSys.ioctl(@fd, request, *args) < 0
      raise Error.new("uinput refused #{@name}: #{Errno.value.message}")
    end

    # Sends *events*, each `{type, code, value}`, as one report.
    def emit(events : Enumerable({UInt16, UInt16, Int32})) : Nil
      raise Error.new("#{@name} is gone") if @destroyed
      buffer = [] of LibSys::InputEvent
      events.each { |type, code, value| buffer << LibSys::InputEvent.new(type: type, code: code, value: value) }
      buffer << LibSys::InputEvent.new(type: LibSys::EV_SYN)
      bytes = buffer.to_unsafe.as(UInt8*).to_slice(buffer.size * sizeof(LibSys::InputEvent))
      until bytes.empty?
        written = LibC.write(@fd, bytes.to_unsafe, bytes.size)
        raise Error.new("cannot write to #{@name}: #{Errno.value.message}") if written < 0
        bytes += written
      end
    end

    # Returns whether another program holds the device grabbed (EVIOCGRAB),
    # so its events reach that program alone and no window; false when
    # the device's event node cannot be opened.
    #
    # It grabs the device for a moment to find out: call it only between
    # reports.
    def grabbed? : Bool
      path = event_path || return false
      fd = LibC.open(path, LibC::O_RDONLY | LibC::O_NONBLOCK | LibC::O_CLOEXEC)
      return false if fd < 0
      begin
        return Errno.value == Errno::EBUSY if LibSys.ioctl(fd, LibSys::EVIOCGRAB, 1) < 0
        LibSys.ioctl(fd, LibSys::EVIOCGRAB, 0)
        false
      ensure
        LibC.close(fd)
      end
    end

    # The device's /dev/input/event* node, found once through sysfs.
    private def event_path : String?
      @event_path ||= begin
        name = Bytes.new(64)
        return if LibSys.ioctl(@fd, LibSys::UI_GET_SYSNAME, name.to_unsafe) < 0
        sys = String.new(name.to_unsafe)
        event = Dir.children("/sys/devices/virtual/input/#{sys}").find(&.starts_with?("event")) || return
        "/dev/input/#{event}"
      rescue File::Error
        nil
      end
    end

    # Removes the device; the kernel releases keys and buttons it held.
    def destroy : Nil
      return if @destroyed
      @destroyed = true
      LibSys.ioctl(@fd, LibSys::UI_DEV_DESTROY)
      LibC.close(@fd)
    end

    def finalize
      destroy
    end
  end

  # Serializes the input of a `Live` session with its stop, so a stop
  # between two calls cannot leave a key down.
  private class Guard
    getter? stopped = false
    @lock = Thread::Mutex.new
    @devices = [] of Uinput
    # Devices whose grab `#emit` has checked.
    @checked = [] of Uinput

    def initialize(@pace : Time::Span)
    end

    # Creates a device with *args* and waits *delay* for the compositor to
    # open it.
    def device(delay : Time::Span, *args, **options) : Uinput
      device = @lock.synchronize do
        raise Stopped.new("the stop key was pressed") if @stopped
        Uinput.new(*args, **options).tap { |created| @devices << created }
      end
      sleep delay
      device
    end

    # Emits *events* on *device*, then waits the pace so the compositor
    # reads devices in the order they were written to.
    #
    # The first report of a device that another program holds grabbed,
    # such as an input sharing tool, prints a note: its input goes where
    # that program sends it, which may be no window here.
    def emit(device : Uinput, events : Enumerable({UInt16, UInt16, Int32})) : Nil
      note_grab(device)
      @lock.synchronize do
        raise Stopped.new("the stop key was pressed") if @stopped
        device.emit(events)
      end
      sleep @pace
    end

    # Waits up to *time* for another program to grab *device*, returning
    # early once one did; a program that grabs every keyboard, such as an
    # input sharing tool, does so a moment after the device appears, and
    # keys sent meanwhile may go astray.
    def await_grab(device : Uinput, time : Time::Span) : Nil
      deadline = Time.instant + time
      while Time.instant < deadline
        return if @lock.synchronize { @stopped || device.grabbed? }
        sleep 100.milliseconds
      end
    end

    # Returns the names of the devices another program holds grabbed.
    def grabbed : Array(String)
      @lock.synchronize { @devices.select(&.grabbed?).map(&.name) }
    end

    private def note_grab(device : Uinput) : Nil
      return if @checked.any?(&.same?(device))
      @checked << device
      return unless device.grabbed?
      STDERR.puts "note: another program grabbed #{device.name}; its input goes where that program sends it"
    end

    # Removes every device and refuses further input.
    def stop : Nil
      @lock.synchronize do
        @stopped = true
        @devices.each(&.destroy)
        @devices.clear
        @checked.clear
      end
    end
  end

  # :nodoc:
  # Watches keyboards for a key and calls back once on its first press.
  #
  # Keyboards that appear later are watched too: one plugged in, or the
  # virtual one an input sharing tool makes when it restarts.
  class StopWatch
    # Prefix of the devices poltergeist makes, which never trip the stop.
    PREFIX = "poltergeist"

    # How often to look for new keyboards.
    private SCAN = 500.milliseconds

    # Where to find the keyboards that have *key*.
    class Devices
      def initialize(@key : Key)
      end

      def paths : Array(String)
        Dir.glob("/dev/input/event*")
      end

      # Returns whether the event device open at *fd* has the key and is not
      # poltergeist's own.
      def watch?(fd : Int32) : Bool
        name = Bytes.new(256)
        length = LibSys.ioctl(fd, ioc_read(0x06, name.size), name.to_unsafe)
        return false if length > 0 && String.new(name[0, length - 1]).starts_with?(PREFIX)
        bits = Bytes.new(96)
        return false if LibSys.ioctl(fd, ioc_read(0x20 + LibSys::EV_KEY, bits.size), bits.to_unsafe) < 0
        code = @key.value
        bits[code // 8].bit(code % 8) == 1
      end

      # The EVIOCG* request reading *size* bytes for command *number*.
      private def ioc_read(number : Int, size : Int) : UInt64
        0x8000_0000_u64 | (size.to_u64 << 16) | (0x45_u64 << 8) | number.to_u64
      end
    end

    # A device looked at: the node it was, as paths are used again, and its
    # descriptor while it is watched.
    private record Seen, info : File::Info, fd : Int32?

    @seen = {} of String => Seen
    @wake_read : Int32
    @wake_write : Int32
    @thread : Thread?

    def initialize(@key : Key, @devices : Devices = Devices.new(key), &@on_stop : ->)
      @wake_read, @wake_write = Fd.pipe
      scan
      @thread = Thread.new { run }
    end

    # Opens the devices that appeared and drops those that are gone.
    private def scan : Nil
      paths = @devices.paths
      (@seen.keys - paths).each { |path| forget(path) }
      paths.each do |path|
        info = File.info?(path) || next
        if seen = @seen[path]?
          next if seen.info.same_file?(info)
          forget(path)
        end
        fd = LibC.open(path, LibC::O_RDONLY | LibC::O_NONBLOCK | LibC::O_CLOEXEC)
        # a new node may not be readable yet: try again on the next scan
        next if fd < 0
        watched = @devices.watch?(fd)
        LibC.close(fd) unless watched
        @seen[path] = Seen.new(info, watched ? fd : nil)
      end
    end

    private def forget(path : String) : Nil
      @seen.delete(path).try(&.fd).try { |fd| LibC.close(fd) }
    end

    private def run : Nil
      timeout = LibC::Timespec.new(tv_sec: 0, tv_nsec: SCAN.nanoseconds)
      scanned = Time.instant
      loop do
        watched = @seen.compact_map { |path, seen| seen.fd.try { |fd| {path, fd} } }
        polls = watched.map { |_, fd| LibSys::PollFd.new(fd: fd, events: LibSys::POLLIN) }
        polls << LibSys::PollFd.new(fd: @wake_read, events: LibSys::POLLIN)
        ready = LibSys.ppoll(polls.to_unsafe, polls.size, pointerof(timeout), ::Pointer(Void).null)
        break if ready < 0 && Errno.value != Errno::EINTR
        if ready > 0
          break if polls.last.revents != 0
          watched.each_with_index do |(path, fd), index|
            revents = polls[index].revents
            next if revents == 0
            if pressed?(fd)
              @on_stop.call
              return
            end
            # gone; the next scan opens what took its place
            forget(path) if revents & ~LibSys::POLLIN != 0
          end
        end
        next if scanned.elapsed < SCAN
        scan
        scanned = Time.instant
      end
    end

    # Reads the events waiting at *fd*; returns whether the key went down.
    private def pressed?(fd : Int32) : Bool
      event = LibSys::InputEvent.new
      while LibC.read(fd, pointerof(event), sizeof(LibSys::InputEvent)) == sizeof(LibSys::InputEvent)
        return true if event.type == LibSys::EV_KEY && event.code == @key.value && event.value == 1
      end
      false
    end

    # Stops watching.
    def close : Nil
      return unless thread = @thread
      @thread = nil
      LibC.write(@wake_write, "x".to_unsafe, 1)
      thread.join
      @seen.keys.each { |path| forget(path) }
      {@wake_read, @wake_write}.each { |descriptor| LibC.close(descriptor) }
    end
  end
end
