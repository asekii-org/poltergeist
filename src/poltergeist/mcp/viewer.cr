require "base64"
require "digest/crc32"
require "json"
require "socket"
require "./sessions"

# :nodoc:
# Streams what the sessions show to the client's own interface, over a Unix
# socket beside the protocol: a client runs its hooks on every tool call, so
# polling a tool would run them all the time.
#
# A viewer sends the id of the session to picture, or an empty line for the
# newest, and gets a line of JSON now and whenever something changed.
class Poltergeist::MCP::Viewer
  # How often to look.
  private PERIOD = 500.milliseconds
  # The longest edge of the pictures sent.
  private MAX_SIZE = 960

  getter path : String

  def initialize(@sessions : Sessions)
    @path = File.join(@sessions.dir, "view.sock")
    @server = UNIXServer.new(@path)
    spawn do
      while client = @server.accept?
        serve(client)
      end
    end
  end

  def close : Nil
    @server.close
  end

  # Copies what the viewer at *path* says about *session* to *output* until
  # it ends.
  def self.watch(path : String, session : String, output : IO) : Nil
    UNIXSocket.open(path) do |socket|
      socket.puts(session)
      while line = socket.gets
        output.puts(line)
        output.flush
      end
    end
  rescue IO::Error
    # the server or the reader is gone
  end

  private def serve(client : UNIXSocket) : Nil
    spawn do
      id = client.gets || ""
      last = nil
      loop do
        line = describe(id)
        client.puts(line) if line != last
        last = line
        sleep PERIOD
      end
    rescue IO::Error
    ensure
      client.close
    end
  end

  private def describe(id : String) : String
    chosen = @sessions.all.find { |session| session.id == id } || @sessions.all.last?
    image = chosen.try { |session| glance(session) }
    JSON.build do |json|
      json.object do
        json.field("sessions") { json.array { @sessions.all.each { |session| outline(session, json) } } }
        json.field "session", chosen.try(&.id)
        json.field "revision", image && "#{image.width}x#{image.height}-#{Digest::CRC32.checksum(image.pixels)}"
        json.field "png", image && encode(image)
      end
    end
  rescue ex : Error | Failure | Harness::Image::Error
    # the session closes in between
    {sessions: [] of String, session: nil, revision: nil, png: nil}.to_json
  end

  # Returns what *session* shows: a nested one as it is now, the live
  # desktop as the agent saw it last. The user sees their own desktop, and
  # nothing but the agent's calls may talk to KWin.
  private def glance(session : Session) : Harness::Image?
    desktop = session.desktop
    image = desktop.is_a?(Desktops::Nested) ? desktop.shot(desktop.area) : session.seen
    image.try(&.fit(MAX_SIZE))
  end

  # The PNG of the last picture, as screens mostly stand still.
  @encoded : {Harness::Image, String}?

  private def encode(image : Harness::Image) : String
    if (encoded = @encoded) && encoded[0] == image
      return encoded[1]
    end
    png = IO::Memory.new
    image.write(png)
    Base64.strict_encode(png.to_slice).tap { |text| @encoded = {image, text} }
  end

  private def outline(session : Session, json : JSON::Builder) : Nil
    desktop = session.desktop
    nested = desktop.is_a?(Desktops::Nested)
    json.object do
      json.field "id", session.id
      json.field "isLive", !nested
      json.field "width", desktop.area.width
      json.field "height", desktop.area.height
      json.field "programs", session.programs.map { |program| {command: program.command.join(' '), state: program.state} }
      json.field "windows", nested ? desktop.windows.map { |window| {title: window.title, isFocused: window.focused} } : [] of String
    end
  end
end
