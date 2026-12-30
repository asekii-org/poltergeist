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
# A viewer sends one line. `watch ID`, without an id for the newest session,
# gets a line of JSON now and whenever something changed; `close ID` closes a
# session and gets what `session_close` says.
class Poltergeist::MCP::Viewer
  # How often to look.
  private PERIOD = 500.milliseconds
  # The longest edge of the pictures sent.
  private MAX_SIZE = 960

  getter path : String

  # Listens on *path*; *close* runs the tool `session_close` for an id.
  def initialize(@sessions : Sessions, @path : String, @close : String -> String)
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

  # Sends *request* to the server at *path* and copies its lines to *output*
  # until it ends.
  def self.ask(path : String, request : String, output : IO) : Nil
    socket = begin
      UNIXSocket.new(path)
    rescue ex : IO::Error
      raise Failure.new("no server at #{path}: #{ex.message}")
    end
    begin
      socket.puts(request)
      while line = socket.gets
        output.puts(line)
        output.flush
      end
    rescue IO::Error
      # the server or the reader is gone
    ensure
      socket.close
    end
  end

  private def serve(client : UNIXSocket) : Nil
    spawn do
      verb, _, id = (client.gets || "").partition(' ')
      if verb == "close"
        client.puts(@close.call(id))
        next
      end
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
    image = chosen.try { |session| session.peek { |desktop| glance(session, desktop) } }
    JSON.build do |json|
      json.object do
        json.field("sessions") { json.array { @sessions.all.each { |session| session.peek { |desktop| outline(session, desktop, json) } } } }
        json.field "session", chosen.try(&.id)
        json.field "revision", image && "#{image.width}x#{image.height}-#{Digest::CRC32.checksum(image.pixels)}"
        json.field "png", image && encode(image)
      end
    end
  rescue ex : Error | Failure | Harness::Image::Error | IO::Error
    # the compositor is gone
    {sessions: [] of String, session: nil, revision: nil, png: nil}.to_json
  end

  # Returns what *session* shows: a nested one as it is now, the live
  # desktop as the agent saw it last. The user sees their own desktop, and
  # nothing but the agent's calls may talk to KWin.
  private def glance(session : Session, desktop : Desktop) : Harness::Image?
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
    image.write(png, Harness::Image::FAST)
    Base64.strict_encode(png.to_slice).tap { |text| @encoded = {image, text} }
  end

  private def outline(session : Session, desktop : Desktop, json : JSON::Builder) : Nil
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
