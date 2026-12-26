module Poltergeist
  # A picture of the session's screen, in buffer pixels (logical size ×
  # scale).
  class Screenshot
    getter width : Int32
    getter height : Int32
    # Returns the pixels as straight RGBA, top row first.
    getter pixels : Bytes

    # Returns a screenshot of *width* × *height* RGBA *pixels*.
    def initialize(@width : Int32, @height : Int32, @pixels : Bytes)
      raise ArgumentError.new("#{pixels.size} bytes do not fit #{width}x#{height} RGBA") if pixels.size != width * height * 4
    end

    # Returns the pixel at (*x*, *y*) as {red, green, blue, alpha}.
    def [](x : Int32, y : Int32) : {UInt8, UInt8, UInt8, UInt8}
      raise IndexError.new("pixel (#{x}, #{y}) is outside #{width}x#{height}") unless 0 <= x < width && 0 <= y < height
      i = (y * width + x) * 4
      {@pixels[i], @pixels[i + 1], @pixels[i + 2], @pixels[i + 3]}
    end

    # Writes the screenshot to *path* as a PNG file.
    def save(path : Path | String) : Nil
      File.open(path, "w") { |io| to_png(io) }
    end

    # Writes the screenshot to *io* as PNG.
    def to_png(io : IO) : Nil
      io.write(Bytes[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
      header = IO::Memory.new
      header.write_bytes(width.to_u32, IO::ByteFormat::BigEndian)
      header.write_bytes(height.to_u32, IO::ByteFormat::BigEndian)
      header.write(Bytes[8, 6, 0, 0, 0]) # 8 bits, RGBA, deflate, no filter, no interlace
      chunk(io, "IHDR", header.to_slice)
      data = IO::Memory.new
      Compress::Zlib::Writer.open(data) do |zlib|
        row = width * 4
        height.times do |y|
          zlib.write_byte(0_u8)
          zlib.write(@pixels[y * row, row])
        end
      end
      chunk(io, "IDAT", data.to_slice)
      chunk(io, "IEND", Bytes.empty)
    end

    private def chunk(io : IO, type : String, data : Bytes) : Nil
      io.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
      io << type
      io.write(data)
      crc = Digest::CRC32.update(data, Digest::CRC32.update(type.to_slice, Digest::CRC32.initial))
      io.write_bytes(crc, IO::ByteFormat::BigEndian)
    end
  end

  # Takes screenshots of the session's output through zwlr_screencopy_v1.
  private class Screencopy
    # wl_shm formats, as little-endian words; the byte order in memory is
    # reversed.
    XRGB8888 =          1_u32
    ARGB8888 =          0_u32
    XBGR8888 = 0x34324258_u32
    ABGR8888 = 0x34324241_u32

    @manager : Wayland::Protocol::ZwlrScreencopyManagerV1
    @shm : Wayland::Protocol::WlShm
    @output : Wayland::Protocol::WlOutput

    def initialize(@client : Client)
      @manager = @client.bind(Wayland::Protocol::ZwlrScreencopyManagerV1)
      @shm = @client.bind(Wayland::Protocol::WlShm)
      @output = @client.bind(Wayland::Protocol::WlOutput)
    end

    # ameba:disable Metrics/CyclomaticComplexity
    def take(timeout : Time::Span) : Screenshot
      format = width = height = stride = 0_u32
      inverted = ready = failed = false
      frame = @manager.capture_output(0, @output, @client.queue) do |_, _, event|
        case event
        when Wayland::Protocol::ZwlrScreencopyFrameV1::Event::Buffer
          if format_supported?(event.format.raw) && width == 0
            format, width, height, stride = event.format.raw, event.width, event.height, event.stride
          end
        when Wayland::Protocol::ZwlrScreencopyFrameV1::Event::Flags  then inverted = event.flags.raw & 1 != 0
        when Wayland::Protocol::ZwlrScreencopyFrameV1::Event::Ready  then ready = true
        when Wayland::Protocol::ZwlrScreencopyFrameV1::Event::Failed then failed = true
        end
      end
      @client.roundtrip
      raise Error.new("the compositor offers no shared-memory format poltergeist reads") if width == 0
      size = (stride * height).to_i32
      fd = Fd.memory("poltergeist-screenshot", size)
      memory = LibC.mmap(nil, size, LibC::PROT_READ | LibC::PROT_WRITE, LibC::MAP_SHARED, fd, 0)
      raise Error.new("cannot map a memory file: #{Errno.value.message}") if memory == LibC::MAP_FAILED
      pool = @shm.create_pool(fd, size, Wayland::NoopData.new)
      buffer = pool.create_buffer(0, width.to_i32, height.to_i32, stride.to_i32,
        Wayland::Protocol::WlShm::Format.from_value(format), Wayland::NoopData.new)
      begin
        frame.copy(buffer)
        deadline = Time.instant + timeout
        until ready || failed
          raise Error.new("the compositor sent no screenshot within #{timeout}") if Time.instant > deadline
          sleep 1.millisecond
          @client.roundtrip
        end
        raise Error.new("the compositor could not take a screenshot") if failed
        rgba(memory.as(UInt8*).to_slice(size), format, width.to_i32, height.to_i32, stride.to_i32, inverted)
      ensure
        buffer.destroy
        pool.destroy
        frame.destroy
        LibC.munmap(memory, size)
        LibC.close(fd)
      end
    end

    private def format_supported?(format : UInt32) : Bool
      format.in?(XRGB8888, ARGB8888, XBGR8888, ABGR8888)
    end

    private def rgba(raw : Bytes, format : UInt32, width : Int32, height : Int32, stride : Int32, inverted : Bool) : Screenshot
      pixels = Bytes.new(width * height * 4)
      swap = format.in?(XRGB8888, ARGB8888)
      opaque = format.in?(XRGB8888, XBGR8888)
      height.times do |y|
        source = raw[(inverted ? height - 1 - y : y) * stride, width * 4]
        target = pixels[y * width * 4, width * 4]
        width.times do |x|
          i = x * 4
          target[i] = source[swap ? i + 2 : i]
          target[i + 1] = source[i + 1]
          target[i + 2] = source[swap ? i : i + 2]
          target[i + 3] = opaque ? 255_u8 : source[i + 3]
        end
      end
      Screenshot.new(width, height, pixels)
    end
  end
end
