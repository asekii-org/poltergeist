module Poltergeist
  # sway's IPC socket.
  private class Sway
    MAGIC       = "i3-ipc"
    RUN_COMMAND = 0_u32

    def initialize(@path : String)
    end

    # Runs *command*; raises `Error` with sway's message when it fails.
    def command(command : String) : Nil
      message(RUN_COMMAND, command).as_a.each do |result|
        next if result["success"].as_bool
        raise Error.new("sway refused #{command.inspect}: #{result["error"]?.try(&.as_s) || "no reason given"}")
      end
    end

    private def message(type : UInt32, payload : String) : JSON::Any
      UNIXSocket.open(@path) do |socket|
        socket << MAGIC
        socket.write_bytes(payload.bytesize.to_u32, IO::ByteFormat::SystemEndian)
        socket.write_bytes(type, IO::ByteFormat::SystemEndian)
        socket << payload
        socket.flush
        socket.read_string(MAGIC.bytesize)
        size = socket.read_bytes(UInt32, IO::ByteFormat::SystemEndian)
        socket.read_bytes(UInt32, IO::ByteFormat::SystemEndian)
        JSON.parse(socket.read_string(size))
      end
    end
  end
end
