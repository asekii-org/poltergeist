require "./spec_helper"

describe Poltergeist do
  it "exposes the shard.yml version" do
    Poltergeist::VERSION.should match(/\A\d+\.\d+\.\d+/)
  end
end

describe Poltergeist::Key do
  it "carries evdev codes" do
    Poltergeist::Key::A.value.should eq 30
    Poltergeist::Key::Enter.value.should eq 28
    Poltergeist::Key::F12.value.should eq 88
    Poltergeist::Button::Left.value.should eq 0x110
  end
end

describe Poltergeist::Nested do
  it "reports a missing sway" do
    Poltergeist::Nested.available?("poltergeist-no-such-sway").should be_false
    expect_raises(Poltergeist::Error, /not installed/) do
      Poltergeist::Nested.new(sway: "poltergeist-no-such-sway")
    end
  end

  it "rejects bad sizes and unknown layouts" do
    expect_raises(ArgumentError) { Poltergeist::Nested.new(0, 600) }
    expect_raises(ArgumentError) { Poltergeist::Nested.new(layout: "poltergeist-no-such-layout") }
  end
end

describe "Poltergeist::Nested session" do
  unless Poltergeist::Nested.available?
    pending("sway is not installed") { }
    next
  end

  it "runs sway with a virtual keyboard and pointer and stops it on close" do
    dir = ""
    Poltergeist::Nested.open(640, 480) do |session|
      session.display.should_not be_empty
      session.env["WAYLAND_DISPLAY"].should eq session.display
      dir = File.dirname(session.env["SWAYSOCK"])
      {session.width, session.height}.should eq({640, 480})
      types = sway_query(session, GET_INPUTS).as_a.map(&.["type"].as_s)
      types.should contain "keyboard"
      types.should contain "pointer"
      session.closed?.should be_false
      session.close
      expect_raises(Poltergeist::Error, "the session is closed") { session.screenshot }
    end
    File.exists?(dir).should be_false
  end

  it "runs without XDG_RUNTIME_DIR" do
    saved = ENV.delete("XDG_RUNTIME_DIR")
    begin
      Poltergeist::Nested.open(320, 240) do |session|
        session.env["WAYLAND_DISPLAY"].should start_with(session.env["XDG_RUNTIME_DIR"])
        session.screenshot.width.should eq 320
        session.clipboard.text = "kept apart"
        session.clipboard.text.should eq "kept apart"
      end
    ensure
      ENV["XDG_RUNTIME_DIR"] = saved
    end
  end

  it "scales the output and runs commands" do
    Poltergeist::Nested.open(800, 600) do |session|
      session.scale = 2.0
      {session.width, session.height}.should eq({400, 300})
      sway_query(session, GET_OUTPUTS).as_a.first["scale"].as_f.should eq 2.0
      expect_raises(Poltergeist::Error, /sway refused/) { session.command("no-such-command") }
    end
  end

  it "lists windows with their content area" do
    unless foot = Process.find_executable("foot")
      pending!("foot is not installed")
    end
    Poltergeist::Nested.open(800, 600) do |session|
      session.windows.should be_empty
      process = Process.new(foot, ["--app-id", "poltergeist-spec", "-o", "pad=0x0", "-o", "resize-by-cells=no", "sleep", "30"], env: session.env)
      begin
        window = nil
        deadline = Time.instant + 5.seconds
        until (window = session.windows.find { |each| each.app_id == "poltergeist-spec" }) || Time.instant > deadline
          sleep 20.milliseconds
        end
        window = window.should_not be_nil
        window.pid.should eq process.pid
        window.focused?.should be_true
        {window.x, window.y, window.width, window.height}.should eq({0, 0, 800, 600})
        session.command(%([con_id=#{window.id}] floating enable, resize set 300 200, move absolute position 50 60))
        moved = session.windows.find!(&.id.== window.id)
        {moved.x, moved.y, moved.width, moved.height}.should eq({50, 60, 300, 200})
      ensure
        process.terminate
        process.wait
      end
    end
  end

  it "presses, holds and types keys" do
    Poltergeist::Nested.open do |session|
      keyboard = session.keyboard
      keyboard.press(:left_shift)
      keyboard.held?(:left_shift).should be_true
      keyboard.release(:left_shift)
      keyboard.held?(:left_shift).should be_false
      keyboard.tap(:s, :control)
      keyboard.hold(:alt) { keyboard.held?(:left_alt).should be_true }
      keyboard.held?(:left_alt).should be_false
      keyboard.type("Hello, World!\n")
      expect_raises(ArgumentError, /cannot type/) { keyboard.type("aé") }
      keyboard.held?(:a).should be_false
    end
  end

  it "types with another layout" do
    Poltergeist::Nested.open(layout: "de") do |session|
      session.keyboard.type("äöüß")
    end
  end

  it "moves, clicks and scrolls" do
    Poltergeist::Nested.open do |session|
      pointer = session.pointer
      pointer.move_to(10, 20)
      pointer.move_by(5, 5)
      pointer.press(:right)
      pointer.held?(:right).should be_true
      pointer.release_all
      pointer.held?(:right).should be_false
      pointer.click(count: 2)
      pointer.wheel(dy: 2, dx: -1)
      pointer.scroll(dy: -12.5)
      pointer.scroll_end
      pointer.scroll_end
    end
  end

  it "tells when the output last changed" do
    pending! "sway is not installed" unless Poltergeist::Nested.available?
    Poltergeist::Nested.open(400, 300) do |session|
      session.changed_at
      sleep 100.milliseconds
      before = session.changed_at.should_not be_nil
      sleep 100.milliseconds
      session.changed_at.should eq(before)
      # a new scale draws everything again, in a buffer of another size
      2.times do |i|
        start = Time.instant
        session.scale = 2.0 - i
        sleep 100.milliseconds
        session.changed_at.should_not(be_nil).should be > start
      end
      settled = session.changed_at
      session.screenshot
      sleep 50.milliseconds
      session.changed_at.should eq(settled)
    end
  end
end
