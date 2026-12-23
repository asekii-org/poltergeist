require "../spec_helper"

alias LibSys = Poltergeist::LibSys

EVIOCGRAB = 0x40044590_u64

# Grabs the uinput device named *name* so no compositor sees its events,
# and reads them back.
class Grab
  @fd : Int32

  def initialize(name : String)
    @fd = -1
    deadline = Time.instant + 3.seconds
    while @fd < 0
      if node = Grab.node(name)
        @fd = LibC.open("/dev/input/#{node}", LibC::O_RDONLY | LibC::O_NONBLOCK | LibC::O_CLOEXEC)
      end
      raise "no device #{name}" if @fd < 0 && Time.instant > deadline
      sleep 20.milliseconds if @fd < 0
    end
    raise "cannot grab #{name}" if LibSys.ioctl(@fd, EVIOCGRAB, 1) < 0
  end

  # Returns the event node of the newest device named *name*.
  def self.node(name : String) : String?
    File.read("/proc/bus/input/devices").split("\n\n").reverse_each do |block|
      next unless block.includes?(%(N: Name="#{name}"))
      return block[/event\d+/]?
    end
  end

  # Returns the events read within *timeout*, without SYN reports.
  def events(timeout : Time::Span = 300.milliseconds) : Array({UInt16, UInt16, Int32})
    result = [] of {UInt16, UInt16, Int32}
    deadline = Time.instant + timeout
    event = LibSys::InputEvent.new
    while Time.instant < deadline
      if LibC.read(@fd, pointerof(event), sizeof(LibSys::InputEvent)) == sizeof(LibSys::InputEvent)
        result << {event.type, event.code, event.value} unless event.type == LibSys::EV_SYN
      else
        sleep 10.milliseconds
      end
    end
    result
  end

  def close : Nil
    LibC.close(@fd)
  end
end

KEY = LibSys::EV_KEY
REL = LibSys::EV_REL
ABS = LibSys::EV_ABS

UINPUT = File::Info.writable?("/dev/uinput")

def live(&)
  pending! "needs write access to /dev/uinput" unless UINPUT
  Poltergeist::Nested.open(800, 600) do |nested|
    Poltergeist::Live.open(nested.display, layout: "us", stop: nil, settle: 200.milliseconds) do |session|
      yield session
    end
  end
end

describe Poltergeist::Live do
  it "reads the screens and the keymap of the session" do
    pending! "needs write access to /dev/uinput" unless UINPUT
    Poltergeist::Nested.open(800, 600) do |nested|
      Poltergeist::Live.open(nested.display, stop: nil) do |session|
        session.screens.size.should eq(1)
        {session.x, session.y, session.width, session.height}.should eq({0, 0, 800, 600})
      end
    end
  end

  it "types through a kernel keyboard" do
    live do |session|
      keyboard = session.keyboard
      session.grabbed.should be_empty
      grab = Grab.new("poltergeist keyboard #{Process.pid}")
      session.grabbed.should eq(["poltergeist keyboard #{Process.pid}"])
      keyboard.type("aB")
      grab.events.should eq([
        {KEY, 30_u16, 1}, {KEY, 30_u16, 0},
        {KEY, 42_u16, 1}, {KEY, 48_u16, 1}, {KEY, 48_u16, 0}, {KEY, 42_u16, 0},
      ])
      keyboard.press(Poltergeist::Key::LeftControl)
      session.close
      keyboard.held?(Poltergeist::Key::LeftControl).should be_false
      grab.close
    end
  end

  it "points, clicks and turns the wheel" do
    live do |session|
      pointer = session.pointer
      grab = Grab.new("poltergeist pointer #{Process.pid}")
      pointer.move_to(400, 150)
      pointer.click
      pointer.wheel(dy: 2)
      grab.events.should eq([
        {ABS, 0_u16, 32768}, {ABS, 1_u16, 16384},
        {KEY, 0x110_u16, 1}, {KEY, 0x110_u16, 0},
        {REL, 8_u16, -2}, {REL, 11_u16, -240},
      ])
      grab.close
    end
  end

  it "scrolls with two fingers on a touchpad and lifts them" do
    live do |session|
      pointer = session.pointer
      pointer.scroll(dy: 10.0)
      grab = Grab.new("poltergeist touchpad #{Process.pid}")
      pointer.scroll(dy: 30.0)
      pointer.scroll_end
      grab.events.should eq([
        {ABS, 0x2f_u16, 0}, {ABS, 0x36_u16, 440},
        {ABS, 0x2f_u16, 1}, {ABS, 0x36_u16, 440}, {ABS, 1_u16, 440},
        {ABS, 0x2f_u16, 0}, {ABS, 0x39_u16, -1}, {ABS, 0x2f_u16, 1}, {ABS, 0x39_u16, -1},
        {KEY, 0x14a_u16, 0}, {KEY, 0x14d_u16, 0},
      ])
      grab.close
    end
  end

  it "spaces the clicks of a double click past libinput's debounce" do
    live do |session|
      pointer = session.pointer
      start = Time.instant
      pointer.click(count: 3)
      (Time.instant - start).should be >= 80.milliseconds
    end
  end

  it "touches with several fingers" do
    live do |session|
      touch = session.touch
      grab = Grab.new("poltergeist touch #{Process.pid}")
      touch.down(0, 0)
      touch.down(800, 600, finger: 1)
      touch.up
      touch.up(1)
      events = grab.events
      events.select { |event| event[0] == KEY }.should eq([{KEY, 0x14a_u16, 1}, {KEY, 0x14a_u16, 0}])
      events.count { |event| event[1] == 0x39 && event[2] >= 0 }.should eq(2)
      events.count { |event| event[1] == 0x39 && event[2] == -1 }.should eq(2)
      events.should contain({ABS, 0x35_u16, 65535})
      expect_raises(ArgumentError) { touch.move(1, 1) }
      expect_raises(ArgumentError) { touch.down(1, 1, finger: 10) }
      grab.close
    end
  end

  it "draws with a pen" do
    live do |session|
      tablet = session.tablet
      grab = Grab.new("poltergeist pen #{Process.pid}")
      tablet.hover(400, 300, tilt_x: 30)
      tablet.draw(400, 300, 0.5)
      tablet.touching?.should be_true
      tablet.leave
      tablet.near?.should be_false
      events = grab.events
      events.select { |event| event[0] == KEY }.should eq([
        {KEY, 0x140_u16, 1}, {KEY, 0x14a_u16, 1}, {KEY, 0x14a_u16, 0}, {KEY, 0x140_u16, 0},
      ])
      events.should contain({ABS, 0x18_u16, 2048})
      events.should contain({ABS, 0x1a_u16, 30})
      expect_raises(ArgumentError) { tablet.press }
      grab.close
    end
  end

  it "refuses input once stopped" do
    live do |session|
      keyboard = session.keyboard
      session.@guard.stop
      session.stopped?.should be_true
      expect_raises(Poltergeist::Stopped) { keyboard.tap(Poltergeist::Key::A) }
      expect_raises(Poltergeist::Stopped) { session.pointer }
    end
  end

  it "shares the clipboard" do
    live do |session|
      session.clipboard.text = "live"
      session.clipboard.text.should eq("live")
    end
  end
end

# Watches the files in *dir*, which need not be input devices.
class TestDevices < Poltergeist::StopWatch::Devices
  def initialize(@dir : String)
    super(Poltergeist::Key::Escape)
  end

  def paths : Array(String)
    Dir.glob(File.join(@dir, "*"))
  end

  def watch?(fd : Int32) : Bool
    true
  end
end

# Makes a FIFO at *path* that stands for a keyboard.
def fake_keyboard(path : String) : Nil
  raise "mkfifo failed" unless LibC.mkfifo(path, 0o600) == 0
end

def press(path : String, *keys : Poltergeist::Key) : Nil
  File.open(path, "w") do |file|
    keys.each do |key|
      event = LibSys::InputEvent.new(type: KEY, code: key.value, value: 1)
      file.write(Bytes.new(pointerof(event).as(UInt8*), sizeof(LibSys::InputEvent)))
    end
  end
end

# Returns whether *stopped* turns true within *time*.
def stops?(stopped : Atomic(Bool)*, time : Time::Span = 2.seconds) : Bool
  deadline = Time.instant + time
  until stopped.value.get || Time.instant > deadline
    sleep 10.milliseconds
  end
  stopped.value.get
end

describe Poltergeist::StopWatch do
  it "calls back on the first press of its key" do
    dir = File.tempname("poltergeist")
    Dir.mkdir(dir)
    fifo = File.join(dir, "keys")
    fake_keyboard(fifo)
    stopped = Atomic(Bool).new(false)
    watch = Poltergeist::StopWatch.new(Poltergeist::Key::Escape, TestDevices.new(dir)) { stopped.set(true) }
    press(fifo, Poltergeist::Key::A)
    stops?(pointerof(stopped), 100.milliseconds).should be_false
    press(fifo, Poltergeist::Key::A, Poltergeist::Key::Escape)
    stops?(pointerof(stopped)).should be_true
    watch.close
    FileUtils.rm_rf(dir)
  end

  it "watches keyboards that appear later or take another's place" do
    dir = File.tempname("poltergeist")
    Dir.mkdir(dir)
    fifo = File.join(dir, "keys")
    stopped = Atomic(Bool).new(false)
    watch = Poltergeist::StopWatch.new(Poltergeist::Key::Escape, TestDevices.new(dir)) { stopped.set(true) }
    fake_keyboard(fifo)
    sleep 700.milliseconds
    File.rename(fifo, "#{dir}.old")
    fake_keyboard(fifo)
    sleep 700.milliseconds
    press(fifo, Poltergeist::Key::Escape)
    stops?(pointerof(stopped)).should be_true
    watch.close
    FileUtils.rm_rf(dir)
    File.delete("#{dir}.old")
  end

  it "skips poltergeist's own devices" do
    pending! "needs write access to /dev/uinput" unless UINPUT
    devices = Poltergeist::StopWatch::Devices.new(Poltergeist::Key::Escape)
    {"poltergeist keyboard spec" => false, "spec keyboard" => true}.each do |name, watched|
      device = Poltergeist::Uinput.new(name, keys: [Poltergeist::Key::Escape.value])
      grab = Grab.new(name)
      fd = LibC.open("/dev/input/#{Grab.node(name)}", LibC::O_RDONLY | LibC::O_NONBLOCK | LibC::O_CLOEXEC)
      devices.watch?(fd).should eq(watched)
      LibC.close(fd)
      grab.close
      device.destroy
    end
  end
end
