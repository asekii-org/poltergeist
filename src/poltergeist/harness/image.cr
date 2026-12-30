require "compress/zlib"
require "digest/crc32"

# :nodoc:
# A rectangle in pixels.
record Poltergeist::Harness::Rect, x : Int32, y : Int32, width : Int32, height : Int32 do
  def includes?(px : Int32, py : Int32) : Bool
    px >= x && py >= y && px < x + width && py < y + height
  end
end

# :nodoc:
# An 8-bit RGBA image with a PNG codec (8-bit, non-interlaced) and a
# tolerant comparison that produces a diff image.
class Poltergeist::Harness::Image
  class Error < Exception
  end

  # The outcome of `#compare`: the differing pixel count and, when the sizes
  # match, a diff image with the differences in red.
  record Comparison, differing : Int32, total : Int32, diff : Image?

  private SIGNATURE = Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  # Bytes per pixel of each supported PNG colour type at bit depth 8.
  private CHANNELS = {0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4}

  getter width : Int32
  getter height : Int32
  getter pixels : Bytes

  def initialize(@width : Int32, @height : Int32, pixels : Bytes? = nil)
    raise Error.new("bad image size #{@width}x#{@height}") if @width < 0 || @height < 0
    @pixels = pixels || Bytes.new(@width * @height * 4)
    raise Error.new("pixel data does not match #{@width}x#{@height}") unless @pixels.size == @width * @height * 4
  end

  def ==(other : Image) : Bool
    width == other.width && height == other.height && pixels == other.pixels
  end

  # Returns the part of the image inside *rect*, clipped to the image.
  def crop(rect : Rect) : Image
    x0 = rect.x.clamp(0, width)
    y0 = rect.y.clamp(0, height)
    x1 = (rect.x + rect.width).clamp(x0, width)
    y1 = (rect.y + rect.height).clamp(y0, height)
    dst = Image.new(x1 - x0, y1 - y0)
    row = dst.width * 4
    dst.height.times do |y|
      src = ((y0 + y) * width + x0) * 4
      @pixels[src, row].copy_to(dst.pixels[y * row, row])
    end
    dst
  end

  # Returns the image stretched to *new_width* × *new_height* by nearest neighbor.
  def scale(new_width : Int32, new_height : Int32) : Image
    dst = Image.new(new_width, new_height)
    new_height.times do |y|
      sy = y * height // new_height
      new_width.times do |x|
        sx = x * width // new_width
        @pixels[(sy * width + sx) * 4, 4].copy_to(dst.pixels[(y * new_width + x) * 4, 4])
      end
    end
    dst
  end

  # Returns the image reduced to *new_width* × *new_height*, each pixel the
  # average of those it covers, so small text stays readable.
  def shrink(new_width : Int32, new_height : Int32) : Image
    unless 0 < new_width <= width && 0 < new_height <= height
      raise Error.new("cannot shrink #{width}x#{height} to #{new_width}x#{new_height}")
    end
    dst = Image.new(new_width, new_height)
    columns = Array.new(new_width) { |x| Image.covered(x, width, new_width) }
    # the sums of each channel over the columns of one source row, and over
    # the source rows of one output row
    row = Slice(UInt32).new(new_width * 4)
    sums = Slice(UInt32).new(new_width * 4)
    summed = -1
    new_height.times do |y|
      top, rows = Image.covered(y, height, new_height)
      sums.fill(0_u32)
      rows.times do |i|
        # neighboring output rows share a source row
        sum_columns(top + i, columns, row) unless summed == top + i
        summed = top + i
        from, to = row.to_unsafe, sums.to_unsafe
        sums.size.times { |j| to[j] &+= from[j] }
      end
      average(sums, columns, rows, dst.pixels[y * new_width * 4, new_width * 4])
    end
    dst
  end

  # Returns the first of the *size* source pixels that pixel *index* of
  # *new_size* covers, and how many it covers.
  protected def self.covered(index : Int32, size : Int32, new_size : Int32) : {Int32, Int32}
    first = (index.to_i64 * size // new_size).to_i32
    {first, (((index + 1).to_i64 * size + new_size - 1) // new_size).to_i32 - first}
  end

  # Sums each channel of source row *y* over every one of *columns*.
  private def sum_columns(y : Int32, columns : Array({Int32, Int32}), sums : Slice(UInt32)) : Nil
    source = @pixels[y * width * 4, width * 4].to_unsafe
    target = sums.to_unsafe
    columns.each do |(first, count)|
      red = green = blue = alpha = 0_u32
      pixel = source + first * 4
      count.times do
        red &+= pixel[0]
        green &+= pixel[1]
        blue &+= pixel[2]
        alpha &+= pixel[3]
        pixel += 4
      end
      target[0] = red
      target[1] = green
      target[2] = blue
      target[3] = alpha
      target += 4
    end
  end

  # Writes *sums* divided by the pixels they cover to *target*.
  private def average(sums : Slice(UInt32), columns : Array({Int32, Int32}), rows : Int32, target : Bytes) : Nil
    source, pixel = sums.to_unsafe, target.to_unsafe
    # the spans of a row differ by a pixel or two
    factors = StaticArray(UInt64, 4).new(0_u64)
    least = columns.min_of(&.[1])
    factors.each_index { |i| factors[i] = ((1_u64 << 32) + (least + i) * rows - 1) // ((least + i) * rows) }
    columns.each do |(_, count)|
      covered = (count * rows).to_u32
      factor = factors.to_unsafe[count - least]
      if covered <= EXACT_RECIPROCAL
        4.times { |i| pixel[i] = ((factor &* source[i]) >> 32).to_u8! }
      else
        4.times { |i| pixel[i] = (source[i] // covered).to_u8! }
      end
      source += 4
      pixel += 4
    end
  end

  # Up to this many pixels, multiplying their sum by a 32-bit reciprocal
  # rounded up equals dividing it: 255 × n² stays below 2³².
  private EXACT_RECIPROCAL = 4096_u32

  # Returns the image shrunk so that no edge is longer than *size*, itself
  # when it already fits.
  def fit(size : Int32) : Image
    factor = size / Math.max(width, height)
    return self unless factor < 1
    shrink(Math.max((width * factor).round.to_i, 1), Math.max((height * factor).round.to_i, 1))
  end

  # Composites *top*, premultiplied like this image, over it with its
  # top left corner at *x*, *y*; the part outside is dropped.
  def over(top : Image, x : Int32, y : Int32) : self
    x0 = x.clamp(0, width)
    x1 = (x + top.width).clamp(x0, width)
    y0 = y.clamp(0, height)
    y1 = (y + top.height).clamp(y0, height)
    src = top.pixels
    (y0...y1).each do |dst_y|
      (x0...x1).each do |dst_x|
        s = ((dst_y - y) * top.width + dst_x - x) * 4
        d = (dst_y * width + dst_x) * 4
        keep = 255 - src[s + 3].to_i32
        4.times do |channel|
          @pixels[d + channel] = (src[s + channel].to_i32 + (@pixels[d + channel].to_i32 * keep + 127) // 255).clamp(0, 255).to_u8
        end
      end
    end
    self
  end

  # Makes every pixel opaque, which composites a premultiplied image over
  # black.
  def opaque! : self
    (3...@pixels.size).step(4) { |i| @pixels[i] = 255_u8 }
    self
  end

  # Compares with *expected*: a pixel differs when a channel differs by more
  # than *tolerance*; pixels inside *masks* are ignored.
  def compare(expected : Image, tolerance : Int32 = 0, masks : Array(Rect) = [] of Rect) : Comparison
    total = Math.max(width * height, expected.width * expected.height)
    return Comparison.new(total, total, nil) unless width == expected.width && height == expected.height
    diff = Image.new(width, height)
    differing = 0
    a = @pixels
    b = expected.pixels
    d = diff.pixels
    height.times do |y|
      width.times do |x|
        i = (y * width + x) * 4
        masked = masks.any?(&.includes?(x, y))
        delta = 0
        4.times { |channel| delta = Math.max(delta, (a[i + channel].to_i32 - b[i + channel].to_i32).abs) }
        if !masked && delta > tolerance
          differing += 1
          d[i] = 255_u8
          d[i + 1] = 0_u8
          d[i + 2] = 0_u8
        else
          gray = ((a[i].to_i32 * 3 + a[i + 1].to_i32 * 6 + a[i + 2].to_i32) // 10 // 3 + (masked ? 40 : 0)).to_u8
          d[i] = gray
          d[i + 1] = gray
          d[i + 2] = masked ? (gray.to_i32 + 60).clamp(0, 255).to_u8 : gray
        end
        d[i + 3] = 255_u8
      end
    end
    Comparison.new(differing, total, diff)
  end

  def self.read(path : String) : Image
    File.open(path) { |file| read(file) }
  rescue ex : IO::Error | File::Error
    raise Error.new("#{path}: #{ex.message}")
  end

  # Decodes a PNG: bit depth 8, any colour type, no interlacing.
  def self.read(io : IO) : Image
    sig = Bytes.new(8)
    io.read_fully(sig)
    raise Error.new("not a PNG") unless sig == SIGNATURE
    width = height = color = 0
    palette = Bytes.empty
    trns = Bytes.empty
    idat = IO::Memory.new
    loop do
      len = io.read_bytes(UInt32, IO::ByteFormat::BigEndian).to_i32
      type = io.read_string(4)
      data = Bytes.new(len)
      io.read_fully(data)
      io.skip(4)
      case type
      when "IHDR" then width, height, color = header(data)
      when "PLTE" then palette = data
      when "tRNS" then trns = data
      when "IDAT" then idat.write(data)
      when "IEND" then break
      end
    end
    channels = CHANNELS[color]? || raise Error.new("PNG colour type #{color} is not supported")
    idat.rewind
    raw = Compress::Zlib::Reader.open(idat, &.getb_to_end)
    stride = width * channels
    raise Error.new("truncated PNG data") if raw.size < (stride + 1) * height
    image = Image.new(width, height)
    prev = Bytes.new(stride)
    cur = Bytes.new(stride)
    height.times do |y|
      filter = raw[y * (stride + 1)]
      line = raw[y * (stride + 1) + 1, stride]
      unfilter(filter, line, prev, cur, channels)
      expand(cur, image.pixels[y * width * 4, width * 4], color, palette, trns)
      prev, cur = cur, prev
    end
    image
  end

  # Returns the width, height and colour type of an IHDR chunk.
  private def self.header(data : Bytes) : {Int32, Int32, Int32}
    depth = data[8].to_i32
    raise Error.new("PNG bit depth #{depth} is not supported") unless depth == 8
    raise Error.new("interlaced PNG is not supported") unless data[12] == 0
    {IO::ByteFormat::BigEndian.decode(UInt32, data[0, 4]).to_i32,
     IO::ByteFormat::BigEndian.decode(UInt32, data[4, 4]).to_i32,
     data[9].to_i32}
  end

  private def self.unfilter(filter : UInt8, line : Bytes, prev : Bytes, cur : Bytes, bpp : Int32) : Nil
    line.size.times do |i|
      a = i >= bpp ? cur[i - bpp].to_i32 : 0
      b = prev[i].to_i32
      c = i >= bpp ? prev[i - bpp].to_i32 : 0
      x = line[i].to_i32
      v = case filter
          when 0 then x
          when 1 then x + a
          when 2 then x + b
          when 3 then x + (a + b) // 2
          when 4
            p = a + b - c
            pa = (p - a).abs
            pb = (p - b).abs
            pc = (p - c).abs
            x + (pa <= pb && pa <= pc ? a : (pb <= pc ? b : c))
          else raise Error.new("bad PNG filter #{filter}")
          end
      cur[i] = (v & 0xFF).to_u8
    end
  end

  private def self.expand(src : Bytes, dst : Bytes, color : Int32, palette : Bytes, trns : Bytes) : Nil
    n = dst.size // 4
    n.times do |i|
      r = g = b = 0_u8
      a = 255_u8
      case color
      when 0
        r = g = b = src[i]
        a = 0_u8 if trns.size >= 2 && trns[1] == src[i]
      when 2
        r, g, b = src[i * 3], src[i * 3 + 1], src[i * 3 + 2]
      when 3
        idx = src[i].to_i32
        if idx * 3 + 2 < palette.size
          r, g, b = palette[idx * 3], palette[idx * 3 + 1], palette[idx * 3 + 2]
        end
        a = trns[idx] if idx < trns.size
      when 4
        r = g = b = src[i * 2]
        a = src[i * 2 + 1]
      else
        r, g, b, a = src[i * 4], src[i * 4 + 1], src[i * 4 + 2], src[i * 4 + 3]
      end
      dst[i * 4] = r
      dst[i * 4 + 1] = g
      dst[i * 4 + 2] = b
      dst[i * 4 + 3] = a
    end
  end

  # Returns whether every pixel is opaque.
  def opaque? : Bool
    pixels = @pixels.to_unsafe
    (width * height).times { |i| return false if pixels[i * 4 + 3] != 255_u8 }
    true
  end

  # The zlib level for pictures that are sent once rather than kept.
  FAST = Compress::Deflate::BEST_SPEED

  # Writes the image as an 8-bit PNG, creating the parent directory.
  def write(path : String) : Nil
    Dir.mkdir_p(File.dirname(path))
    File.open(path, "w") { |file| write(file) }
  end

  # Writes the image as an 8-bit PNG, without an alpha channel when it is
  # opaque, compressed at zlib *level*.
  def write(io : IO, level : Int32 = Compress::Deflate::DEFAULT_COMPRESSION) : Nil
    opaque = opaque?
    io.write(SIGNATURE)
    ihdr = IO::Memory.new
    ihdr.write_bytes(width.to_u32, IO::ByteFormat::BigEndian)
    ihdr.write_bytes(height.to_u32, IO::ByteFormat::BigEndian)
    ihdr.write(Bytes[8, opaque ? 2 : 6, 0, 0, 0])
    chunk(io, "IHDR", ihdr.to_slice)
    data = IO::Memory.new
    Compress::Zlib::Writer.open(data, level) do |zlib|
      # the filter byte, always none, and the row
      line = Bytes.new(1 + width * (opaque ? 3 : 4))
      height.times do |y|
        row = @pixels[y * width * 4, width * 4]
        opaque ? pack(row, line + 1) : row.copy_to(line + 1)
        zlib.write(line)
      end
    end
    chunk(io, "IDAT", data.to_slice)
    chunk(io, "IEND", Bytes.empty)
  end

  # Copies the colors of the RGBA *row* to *target* as RGB.
  private def pack(row : Bytes, target : Bytes) : Nil
    from, to = row.to_unsafe, target.to_unsafe
    width.times do
      to[0] = from[0]
      to[1] = from[1]
      to[2] = from[2]
      from += 4
      to += 3
    end
  end

  private def chunk(io : IO, type : String, data : Bytes) : Nil
    io.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
    head = type.to_slice
    io.write(head)
    io.write(data)
    crc = Digest::CRC32.update(head, Digest::CRC32.initial)
    # zlib's crc32 resets to 0 on a null buffer, which an empty slice has.
    crc = Digest::CRC32.update(data, crc) unless data.empty?
    io.write_bytes(crc, IO::ByteFormat::BigEndian)
  end
end
