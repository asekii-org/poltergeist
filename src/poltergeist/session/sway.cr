module Poltergeist
  # sway's IPC socket.
  private class Sway
    MAGIC          = "i3-ipc"
    RUN_COMMAND    = 0_u32
    GET_WORKSPACES = 1_u32
    GET_OUTPUTS    = 3_u32
    GET_TREE       = 4_u32

    def initialize(@path : String)
    end

    # Runs *command*; raises `Error` with sway's message when it fails.
    def command(command : String) : Nil
      message(RUN_COMMAND, command).as_a.each do |result|
        next if result["success"].as_bool
        raise Error.new("sway refused #{command.inspect}: #{result["error"]?.try(&.as_s) || "no reason given"}")
      end
    end

    # Returns the windows in the layout tree, floating ones included.
    def windows : Array(Window)
      windows = [] of Window
      collect(message(GET_TREE, ""), windows)
      windows
    end

    # Returns the room docks leave other windows on the focused output:
    # `{top, right, bottom, left}` logical pixels.
    def reserved : {Int32, Int32, Int32, Int32}
      workspace = message(GET_WORKSPACES, "").as_a.find(&.["focused"].as_bool) || raise Error.new("sway has no focused workspace")
      output = message(GET_OUTPUTS, "").as_a.find(&.["name"].==(workspace["output"])) || raise Error.new("sway has no output #{workspace["output"]}")
      a, o = workspace["rect"], output["rect"]
      {a["y"].as_i - o["y"].as_i, o["x"].as_i + o["width"].as_i - a["x"].as_i - a["width"].as_i,
       o["y"].as_i + o["height"].as_i - a["y"].as_i - a["height"].as_i, a["x"].as_i - o["x"].as_i}
    end

    private def collect(node : JSON::Any, windows : Array(Window)) : Nil
      if node["pid"]?
        rect = node["rect"]
        content = node["window_rect"]
        windows << Window.new(node["id"].as_i64, node["app_id"]?.try(&.as_s?), node["name"]?.try(&.as_s?),
          node["pid"].as_i64.to_i32, rect["x"].as_i + content["x"].as_i, rect["y"].as_i + content["y"].as_i,
          content["width"].as_i, content["height"].as_i, node["focused"].as_bool,
          (node["fullscreen_mode"]?.try(&.as_i?) || 0) != 0, node["urgent"]?.try(&.as_bool?) || false)
      end
      {"nodes", "floating_nodes"}.each do |key|
        node[key]?.try(&.as_a.each { |child| collect(child, windows) })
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
