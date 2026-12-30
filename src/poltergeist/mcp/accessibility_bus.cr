require "./accessibility"
require "./bus"

# :nodoc:
# The accessibility bus of a nested session, with the registry programs
# announce themselves to.
#
# The desktop's launcher for both needs systemd on some systems, and its bus
# holds the user's own programs.
class Poltergeist::MCP::AccessibilityBus
  # Where distributions put the registry.
  private REGISTRIES = {
    "/usr/libexec/at-spi2-registryd", "/usr/lib/at-spi2-registryd", "/usr/lib/at-spi2-core/at-spi2-registryd",
    "/usr/libexec/at-spi2-core/at-spi2-registryd",
  }

  getter reader : Accessibility

  @bus : Bus
  @registry : Process?

  # Returns the path of the registry, nil when it is not installed.
  def self.registry : String?
    REGISTRIES.find { |path| File::Info.executable?(path) }
  end

  # Starts both for programs with the environment *env*; for *scale* see
  # `Accessibility#initialize`.
  def initialize(env : Hash(String, String?), scale : View -> Float64)
    path = AccessibilityBus.registry || raise Failure.new("controls need at-spi2-core installed")
    @bus = Bus.new(env)
    @reader = Accessibility.new(@bus.address, scale)
    begin
      @registry = Process.new(path, env: env.merge(self.env), output: Process::Redirect::Close, error: Process::Redirect::Close)
        .tap { |process| Reaper.process(process.pid.to_i64) }
      await
    rescue ex
      close
      raise ex.is_a?(IO::Error) ? Failure.new("cannot start #{path}: #{ex.message}") : ex
    end
  end

  # Returns what makes programs report their controls here.
  def env : Hash(String, String?)
    {
      "AT_SPI_BUS_ADDRESS"               => @bus.address,
      "QT_LINUX_ACCESSIBILITY_ALWAYS_ON" => "1",
      "GNOME_ACCESSIBILITY"              => "1", # Firefox
      "NO_AT_BRIDGE"                     => nil,
      "GTK_A11Y"                         => nil,
    } of String => String?
  end

  def close : Nil
    @reader.close
    @registry.try do |process|
      process.terminate unless process.terminated?
      process.wait
    rescue RuntimeError
      # it ended in between
    end
    @bus.close
  end

  # Waits until programs can announce themselves: one that starts earlier
  # stays unknown.
  private def await : Nil
    bus = Harness::DBus.connect(@bus.address)
    begin
      deadline = Time.instant + 2.seconds
      until bus.call(*Harness::DBus::BUS, "NameHasOwner", "s", ["org.a11y.atspi.Registry"] of Harness::DBus::Value).body.first? == true
        raise Failure.new("the accessibility registry did not start") if Time.instant >= deadline
        sleep 5.milliseconds
      end
    ensure
      bus.close
    end
  end
end
