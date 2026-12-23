require "../spec_helper"

describe "Poltergeist::Nested data" do
  it "sets and reads the clipboard and the primary selection" do
    Poltergeist::Nested.open(320, 240) do |session|
      session.clipboard.text.should be_nil
      session.clipboard.text = "héllo"
      session.clipboard.mimes.should contain("text/plain;charset=utf-8")
      session.clipboard.text.should eq("héllo")
      session.clipboard.set({"application/x-test" => Bytes[1, 2, 3]})
      session.clipboard.read("application/x-test").should eq(Bytes[1, 2, 3])
      session.clipboard.text.should be_nil
      session.primary_selection.text = "middle"
      session.primary_selection.text.should eq("middle")
      session.clipboard.clear
      session.clipboard.mimes.should be_empty
    end
  end

  it "takes screenshots in buffer pixels" do
    Poltergeist::Nested.open(320, 240) do |session|
      shot = session.screenshot
      {shot.width, shot.height}.should eq({320, 240})
      shot.pixels.size.should eq(320 * 240 * 4)
      shot[0, 0][3].should eq(255)
      session.scale = 2.0
      {session.screenshot.width, session.screenshot.height}.should eq({320, 240})
      io = IO::Memory.new
      shot.to_png(io)
      io.to_slice[0, 8].should eq(Bytes[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    end
  end

  it "cancels a drag dropped over nothing" do
    Poltergeist::Nested.open(320, 240) do |session|
      drag = session.drag(10, 10, text: "dragged")
      drag.move_to(100, 100)
      drag.target.should be_nil
      drag.drop
      drag.wait.should be_true
      drag.cancelled?.should be_true
      drag.dropped?.should be_false
      session.pointer.held?(Poltergeist::Button::Left).should be_false
    end
  end

  it "reports a missing text field to the input method" do
    Poltergeist::Nested.open(320, 240) do |session|
      session.input_method.active?.should be_false
      session.input_method.surrounding_text.should be_nil
    end
  end
end
