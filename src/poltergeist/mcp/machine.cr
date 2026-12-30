# :nodoc:
# What this machine offers to the two kinds of session.
module Poltergeist::MCP::Machine
  # Returns one line per requirement.
  def self.report : String
    executable = Process.executable_path || PROGRAM_NAME
    lines = {
      {"nested sessions (sway)", Nested.available?, "install sway"},
      {"private session bus (dbus-daemon)", !Process.find_executable("dbus-daemon").nil?, "install dbus-daemon"},
      {"controls (at-spi2-core)", !AccessibilityBus.registry.nil?, "install at-spi2-core"},
      {"live input (/dev/uinput)", File::Info.writable?("/dev/uinput"), "add the user to the input group"},
      {"live windows (KDE Plasma)", kwin?, "live sessions need KDE Plasma 6 on Wayland"},
      {"live screenshots", registered?(executable), "run `#{executable} setup` once"},
    }
    lines.join('\n') { |name, works, hint| "#{name}: #{works ? "yes" : "no; #{hint}"}" }
  end

  private def self.kwin? : Bool
    bus = Harness::DBus.session
    begin
      bus.call("org.kde.KWin", "/Scripting", "org.freedesktop.DBus.Peer", "Ping")
      true
    ensure
      bus.close
    end
  rescue Harness::DBus::Error | IO::Error
    false
  end

  private def self.registered?(executable : String) : Bool
    File.read_lines(Harness::Setup.path(executable)).includes?("Exec=#{executable}")
  rescue File::Error
    false
  end
end
