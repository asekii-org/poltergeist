require "./spec_helper"

describe Poltergeist::Harness::Keymap do
  us = Poltergeist::Harness::Keymap.new("us", nil, "pc105", nil)
  be = Poltergeist::Harness::Keymap.new("be", "oss", "pc105", nil)
  shift = 42_u16

  it "maps characters to evdev keys and modifiers" do
    us.char('a').should eq(Poltergeist::Harness::Keymap::Stroke.new(30, [] of UInt16))
    us.char('A').should eq(Poltergeist::Harness::Keymap::Stroke.new(30, [shift]))
    us.char('\n').should eq(Poltergeist::Harness::Keymap::Stroke.new(28, [] of UInt16))
    us.named("F5").should eq(Poltergeist::Harness::Keymap::Stroke.new(63, [] of UInt16))
    us.char('€').should be_nil
  end

  it "follows the layout" do
    be.char('a').try(&.code).should eq(16)
    be.char('é').should eq(Poltergeist::Harness::Keymap::Stroke.new(3, [] of UInt16))
    be.char('1').should eq(Poltergeist::Harness::Keymap::Stroke.new(2, [shift]))
    be.char('@').try(&.modifiers.size).should eq(1)
    be.modifier("shift").should eq(shift)
    be.modifier("altgr").should_not be_nil
  end
end
