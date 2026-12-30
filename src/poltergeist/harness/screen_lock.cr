require "./dbus"

# :nodoc:
# Whether the user's screen is locked, as `org.freedesktop.ScreenSaver`
# tells.
class Poltergeist::Harness::ScreenLock
  private SERVICE   = "org.freedesktop.ScreenSaver"
  private INTERFACE = "org.freedesktop.ScreenSaver"

  # Returns the state as of the last `#refresh` or signal given to `#take`.
  getter? locked = false

  # Subscribes to the changes on *bus*; whoever reads its signals passes
  # them to `#take`.
  def initialize(@bus : DBus)
    rule = "type='signal',sender='#{SERVICE}',interface='#{INTERFACE}',member='ActiveChanged'"
    @bus.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", "s", [rule] of DBus::Value)
    refresh
  end

  # Asks for the state and returns whether the screen is locked.
  def refresh : Bool
    @locked = @bus.call(SERVICE, "/ScreenSaver", INTERFACE, "GetActive").body.first? == true
  rescue DBus::Error
    # nothing here locks the screen
    @locked = false
  end

  # Takes a signal from the bus.
  def take(signal : DBus::Message) : Nil
    return unless signal.interface == INTERFACE && signal.member == "ActiveChanged"
    @locked = signal.body.first? == true
  end
end
