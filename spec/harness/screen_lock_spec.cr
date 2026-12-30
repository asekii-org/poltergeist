require "./spec_helper"
require "../../src/poltergeist/mcp"

class Poltergeist::Harness::DBus
  # Sends the signal *member* with a boolean *value* to everybody.
  def emit(path : String, interface : String, member : String, value : Bool) : Nil
    body = Marshal.new([] of Int32)
    body.put("b", 0, value)
    fields = [{FIELD_PATH, 'o', path}, {FIELD_INTERFACE, 's', interface}, {FIELD_MEMBER, 's', member},
              {FIELD_SIGNATURE, 'g', "b"}] of {UInt8, Char, String | UInt32}
    send(Kind::Signal, 0_u8, fields, body, [] of Int32)
  end
end

# Yields the address of a session bus of its own.
private def private_bus(&)
  pending! "needs dbus-daemon" unless Process.find_executable("dbus-daemon")
  bus = Poltergeist::MCP::Bus.new({} of String => String?)
  before = ENV["DBUS_SESSION_BUS_ADDRESS"]?
  ENV["DBUS_SESSION_BUS_ADDRESS"] = bus.address
  begin
    yield
  ensure
    ENV["DBUS_SESSION_BUS_ADDRESS"] = before
    bus.close
  end
end

describe Poltergeist::Harness::ScreenLock do
  it "follows the locker, first asking and then listening" do
    private_bus do
      locker = Poltergeist::Harness::DBus.session
      locker.request_name("org.freedesktop.ScreenSaver")
      active = true
      spawn do
        loop do
          call = locker.next
          locker.reply(call, "b", [active] of Poltergeist::Harness::DBus::Value) if call.member == "GetActive"
        end
      rescue Poltergeist::Harness::DBus::Error | IO::Error
      end
      bus = Poltergeist::Harness::DBus.session
      lock = Poltergeist::Harness::ScreenLock.new(bus)
      lock.locked?.should be_true
      active = false
      lock.refresh.should be_false
      locker.emit("/ScreenSaver", "org.freedesktop.ScreenSaver", "ActiveChanged", true)
      lock.take(bus.next)
      lock.locked?.should be_true
      bus.close
      locker.close
    end
  end

  it "is unlocked where nothing locks the screen" do
    private_bus do
      bus = Poltergeist::Harness::DBus.session
      Poltergeist::Harness::ScreenLock.new(bus).locked?.should be_false
      bus.close
    end
  end
end
