require "./spec_helper"

private def gradient(w : Int32, h : Int32) : Poltergeist::Harness::Image
  img = Poltergeist::Harness::Image.new(w, h)
  h.times do |y|
    w.times do |x|
      i = (y * w + x) * 4
      img.pixels[i] = (x * 9).to_u8!
      img.pixels[i + 1] = (y * 7).to_u8!
      img.pixels[i + 2] = ((x + y) * 3).to_u8!
      img.pixels[i + 3] = 255_u8
    end
  end
  img
end

# Averages the covered pixels one output pixel at a time.
private def shrink_plainly(image : Poltergeist::Harness::Image, width : Int32, height : Int32) : Poltergeist::Harness::Image
  dst = Poltergeist::Harness::Image.new(width, height)
  height.times do |y|
    rows = (y * image.height // height)...(((y + 1) * image.height + height - 1) // height)
    width.times do |x|
      columns = (x * image.width // width)...(((x + 1) * image.width + width - 1) // width)
      4.times do |channel|
        sum = 0_u32
        rows.each { |sy| columns.each { |sx| sum += image.pixels[(sy * image.width + sx) * 4 + channel] } }
        dst.pixels[(y * width + x) * 4 + channel] = (sum // (rows.size * columns.size)).to_u8
      end
    end
  end
  dst
end

private def noise(width : Int32, height : Int32) : Poltergeist::Harness::Image
  Poltergeist::Harness::Image.new(width, height, Random.new(7).random_bytes(width * height * 4))
end

describe Poltergeist::Harness::Image do
  it "writes and reads PNG losslessly" do
    img = gradient(17, 9)
    io = IO::Memory.new
    img.write(io)
    io.rewind
    Poltergeist::Harness::Image.read(io).should eq(img)
  end

  it "keeps transparency, and drops the alpha channel of opaque pictures" do
    {noise(13, 7) => 6, noise(13, 7).opaque! => 2}.each do |img, color|
      {Compress::Deflate::DEFAULT_COMPRESSION, Poltergeist::Harness::Image::FAST}.each do |level|
        io = IO::Memory.new
        img.write(io, level)
        io.to_slice[25].should eq(color)
        io.rewind
        Poltergeist::Harness::Image.read(io).should eq(img)
      end
    end
  end

  it "counts differing pixels with tolerance and masks" do
    a = gradient(10, 10)
    b = gradient(10, 10)
    b.pixels[0] = b.pixels[0] &+ 3
    b.pixels[(5 * 10 + 5) * 4 + 1] = 200_u8
    r = b.compare(a)
    {r.differing, r.total}.should eq({2, 100})
    r.diff.should_not be_nil
    b.compare(a, tolerance: 3).differing.should eq(1)
    b.compare(a, tolerance: 3, masks: [Poltergeist::Harness::Rect.new(5, 5, 1, 1)]).differing.should eq(0)
  end

  it "reports a size mismatch without a diff" do
    r = gradient(4, 4).compare(gradient(4, 5))
    r.diff.should be_nil
    r.differing.should eq(r.total)
  end

  it "writes valid chunk checksums, including the empty IEND" do
    io = IO::Memory.new
    gradient(2, 2).write(io)
    io.to_slice[-4, 4].should eq(Bytes[0xAE, 0x42, 0x60, 0x82])
  end

  it "scales by nearest neighbor" do
    img = Poltergeist::Harness::Image.new(2, 1, Bytes[1, 1, 1, 1, 2, 2, 2, 2])
    big = img.scale(4, 2)
    {big.width, big.height}.should eq({4, 2})
    row = [1u8] * 8 + [2u8] * 8
    big.pixels.to_a.should eq(row + row)
  end

  it "crops" do
    img = gradient(8, 8)
    c = img.crop(Poltergeist::Harness::Rect.new(2, 3, 4, 2))
    {c.width, c.height}.should eq({4, 2})
    c.pixels[0, 4].should eq(img.pixels[(3 * 8 + 2) * 4, 4])
  end
  it "composites a premultiplied image over it, clipped" do
    base = Poltergeist::Harness::Image.new(3, 1, Bytes[100, 100, 100, 255, 0, 0, 0, 0, 10, 20, 30, 128])
    top = Poltergeist::Harness::Image.new(2, 1, Bytes[50, 0, 0, 128, 200, 200, 200, 255])
    base.over(top, 1, 0).pixels.should eq(Bytes[100, 100, 100, 255, 50, 0, 0, 128, 200, 200, 200, 255])
    base.over(top, -1, 0).pixels[0, 4].should eq(Bytes[200, 200, 200, 255])
    base.over(top, 3, 0).pixels[8, 4].should eq(Bytes[200, 200, 200, 255])
    half = Poltergeist::Harness::Image.new(1, 1, Bytes[50, 0, 0, 128])
    Poltergeist::Harness::Image.new(1, 1, Bytes[100, 100, 100, 255]).over(half, 0, 0).pixels.should eq(Bytes[100, 50, 50, 255])
  end

  it "makes every pixel opaque" do
    Poltergeist::Harness::Image.new(2, 1, Bytes[1, 2, 3, 0, 4, 5, 6, 9]).opaque!.pixels.should eq(Bytes[1, 2, 3, 255, 4, 5, 6, 255])
  end
end

describe Poltergeist::Harness::Image do
  it "averages the pixels it shrinks together" do
    image = Poltergeist::Harness::Image.new(4, 2)
    image.opaque!
    8.times { |i| image.pixels[i * 4] = (i % 4 < 2 ? 100 : 200).to_u8 }
    image.pixels[0] = 20_u8
    small = image.shrink(2, 1)
    small.pixels.should eq(Bytes[80, 0, 0, 255, 200, 0, 0, 255])
    expect_raises(Poltergeist::Harness::Image::Error) { image.shrink(5, 1) }
  end

  it "shrinks to the exact average at any ratio" do
    { {1920, 1080, 1568, 882}, {101, 67, 100, 66}, {101, 67, 37, 5}, {64, 48, 64, 48}, {50, 40, 1, 40} }.each do |(w, h, nw, nh)|
      image = noise(w, h)
      (image.shrink(nw, nh) == shrink_plainly(image, nw, nh)).should be_true
    end
    # more pixels in one than the fast division covers
    white = Poltergeist::Harness::Image.new(90, 80, Bytes.new(90 * 80 * 4, 255_u8))
    white.shrink(1, 1).pixels.should eq(Bytes[255, 255, 255, 255])
    image = noise(300, 200)
    { {1, 1}, {4, 3}, {5, 4} }.each { |(nw, nh)| (image.shrink(nw, nh) == shrink_plainly(image, nw, nh)).should be_true }
  end
end
