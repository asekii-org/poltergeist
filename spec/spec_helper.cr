require "spec"
require "../src/poltergeist"

# Sends an i3-ipc message to the session's sway and returns the reply.
def sway_query(session : Poltergeist::Nested, type : UInt32) : JSON::Any
  UNIXSocket.open(session.env["SWAYSOCK"]) do |socket|
    socket << "i3-ipc"
    socket.write_bytes(0_u32, IO::ByteFormat::SystemEndian)
    socket.write_bytes(type, IO::ByteFormat::SystemEndian)
    socket.flush
    socket.read_string(6)
    size = socket.read_bytes(UInt32, IO::ByteFormat::SystemEndian)
    socket.read_bytes(UInt32, IO::ByteFormat::SystemEndian)
    JSON.parse(socket.read_string(size))
  end
end

GET_INPUTS  = 100_u32
GET_OUTPUTS =   3_u32
