require "../spec_helper"
require "../../src/poltergeist/mcp"

# Talks to a server in this process as an MCP client does.
class Client
  # A tool's answer.
  record Answer, texts : Array(String), pictures : Array(Poltergeist::Harness::Image), failed : Bool do
    def text : String
      texts.join('\n')
    end
  end

  @id = 0

  def initialize
    input, @requests = IO.pipe
    @replies, output = IO.pipe
    @done = Channel(Nil).new
    spawn do
      Poltergeist::MCP.serve(input, output)
      @done.send(nil)
    end
  end

  def self.open(&) : Nil
    client = new
    begin
      yield client
    ensure
      client.close
    end
  end

  def send(line : String) : Nil
    @requests.puts(line)
    @requests.flush
  end

  def receive : JSON::Any
    JSON.parse(@replies.gets || raise "the server closed")
  end

  def request(method : String, params = {} of String => String) : JSON::Any
    send({jsonrpc: "2.0", id: @id += 1, method: method, params: params}.to_json)
    reply = receive
    reply["id"].should eq(@id)
    reply
  end

  def call(tool : String, **args) : Answer
    result = request("tools/call", {name: tool, arguments: args})["result"]
    content = result["content"].as_a
    texts = content.compact_map(&.["text"]?.try(&.as_s))
    pictures = content.compact_map(&.["data"]?.try(&.as_s)).map { |data| Poltergeist::Harness::Image.read(IO::Memory.new(Base64.decode(data))) }
    Answer.new(texts, pictures, result["isError"].as_bool)
  end

  def close : Nil
    @requests.close
    @done.receive
  end
end

def nested(**options, &)
  pending! "needs sway, foot and dbus-daemon" unless {"sway", "foot", "dbus-daemon"}.all? { |name| Process.find_executable(name) }
  Client.open do |client|
    client.call("session_open", **options).failed.should be_false
    yield client
  end
end

# Starts foot running *script*; returns its pid.
def terminal(client : Client, script : String) : Int32
  answer = client.call("launch", command: ["foot", "--config=/dev/null", "sh", "-c", script])
  answer.text.should contain("window ")
  answer.text[/program (\d+)/, 1].to_i
end

describe Poltergeist::MCP::Server do
  it "introduces itself and lists its tools" do
    Client.open do |client|
      info = client.request("initialize", {protocolVersion: "2025-06-18"})["result"]
      info["serverInfo"]["name"].should eq("poltergeist")
      tools = client.request("tools/list")["result"]["tools"].as_a
      tools.map(&.["name"].as_s).should contain("screenshot")
      tools.each do |tool|
        schema = tool["inputSchema"]
        properties = schema["properties"].as_h.keys
        schema["required"].as_a.each { |name| properties.should contain(name.as_s) }
      end
      client.request("ping")["result"].should eq(JSON::Any.new({} of String => JSON::Any))
    end
  end

  it "answers malformed and unknown requests" do
    Client.open do |client|
      client.send("{nope")
      client.receive["error"]["code"].should eq(-32700)
      client.send("[]")
      client.receive["error"]["code"].should eq(-32600)
      client.request("nope")["error"]["code"].should eq(-32601)
      client.call("nope").failed.should be_true
      client.call("windows").text.should contain("no session is open")
    end
  end

  it "answers a ping during a call and drops a cancelled one" do
    nested do |client|
      client.send({jsonrpc: "2.0", id: "slow", method: "tools/call",
                   params: {name: "wait", arguments: {window: "never", timeout: 60}}}.to_json)
      client.request("ping")["result"].as_h.should be_empty
      client.send({jsonrpc: "2.0", method: "notifications/cancelled", params: {requestId: "slow"}}.to_json)
      client.call("windows").text.should eq("no windows")
    end
  end

  it "types into a program and reads its output" do
    nested do |client|
      pid = terminal(client, "read line; echo \"got $line\" > /proc/$PPID/fd/2; sleep 60")
      answer = client.call("input", window: "foot", steps: [{action: "type", text: "a {B} 1!"}, {action: "key", keys: "Return"}])
      answer.text.should eq("did 2 steps")
      client.call("wait", pid: pid, log: "got a {B} 1!").failed.should be_false
      client.call("program_stop", pid: pid).text.should_not contain("running")
      client.call("wait", gone: "foot").failed.should be_false
    end
  end

  it "types long text without losing or swapping keys" do
    nested do |client|
      path = File.tempname("poltergeist-typed")
      terminal(client, "cat > #{path}")
      line = "The quick BROWN fox; jumps_over 13 {lazy} dogs?! aabbccdd"
      text = "#{line}\n" * 30
      client.call("input", steps: [{action: "type", text: text}, {action: "key", keys: "ctrl+d"}]).failed.should be_false
      client.call("wait", gone: "foot").failed.should be_false
      File.read(path).should eq(text)
    ensure
      path.try { |file| File.delete?(file) }
    end
  end

  it "lists the controls of a Qt program and clicks them by name" do
    pending! "needs kdialog and at-spi2-core" unless Process.find_executable("kdialog") && Poltergeist::MCP::AccessibilityBus.registry
    nested do |client|
      {1, 2}.each do |scale|
        client.call("configure", scale: scale)
        pid = client.call("launch", command: ["kdialog", "--yes-label", "Go", "--no-label", "Leave it", "--yesno", "Really?"]).text[/program (\d+)/, 1].to_i
        controls = client.call("controls").text.lines
        controls.should contain(%(label "Really?" at #{controls.find!(&.starts_with?("label"))[/at (.*)/, 1]}))
        client.call("controls", filter: "leave").text.should match(/\Abutton "Leave it" at \d+,\d+ \d+x\d+/)
        # a part of a name is suggested, never clicked
        missed = client.call("input", steps: [{action: "click", on: "it"}])
        missed.failed.should be_true
        missed.text.should contain(%(names must match whole, there are:\nbutton "Leave it"))
        client.call("input", steps: [{action: "click", on: "Go", x: 1, y: 1}]).text.should contain("not both")
        answer = client.call("input", steps: [{action: "click", on: "button leave it"}])
        answer.text.should eq("did 1 step")
        client.call("wait", pid: pid, exited: true).text.should contain("exited with status 1")
      end
    end
  end

  it "records a task and replays it with other values" do
    pending! "needs kdialog and at-spi2-core" unless Process.find_executable("kdialog") && Poltergeist::MCP::AccessibilityBus.registry
    config = File.tempname("macros")
    ENV["XDG_CONFIG_HOME"] = config
    script = "kdialog --title First --password Key && kdialog --title Second --inputbox City && kdialog --title Third --yes-label Go --yesno Sure?"
    nested(width: 900, height: 700) do |client|
      client.call("record_save", name: "none").text.should contain("call record_start")
      client.call("record_start").text.should eq("recording nested-1")
      launched = client.call("launch", command: ["sh", "-c", script]).text
      client.call("input", steps: [{action: "type", text: "s3cret"}, {action: "key", keys: "Return"}]).failed.should be_false
      client.call("wait", focused: "Second").failed.should be_false
      # a step that fails is no part of it
      client.call("input", steps: [{action: "type", text: "Oslo"}, {action: "click", on: "Nope"}]).failed.should be_true
      client.call("wait", control: "text City", holds: "Oslo").failed.should be_false
      client.call("wait", control: "text City", holds: "Rome", timeout: 0.1).text.should contain(%(holds "Oslo" does not hold "Rome"))
      ok = client.call("controls", filter: %("OK")).text.match!(/at (\d+),(\d+) (\d+)x(\d+)/)
      x, y = ok[1].to_i + ok[3].to_i // 2, ok[2].to_i + ok[4].to_i // 2
      client.call("input", steps: [{action: "click", x: x, y: y}]).failed.should be_false
      client.call("wait", focused: "Third").failed.should be_false
      third = client.call("windows").text[/\A[^:]+/]
      client.call("input", window: third, steps: [{action: "click", on: "Go"}]).failed.should be_false
      client.call("wait", pid: launched[/program (\d+)/, 1].to_i, exited: true).failed.should be_false
      client.call("record_save", name: "t", scope: "user", values: {city: "Rome"}).text.should contain("no step holds")
      client.call("record_save", name: "t", scope: "user", drop: [99]).text.should contain("no steps 99")
      saved = client.call("record_save", name: "t", scope: "user", values: {city: "Oslo"}).text
      saved.should contain("except for password")
      file = File.read(File.join(config, "poltergeist", "macros", "t.yml"))
      file.should_not contain("s3cret")
      {"{{password}}", "{{city}}", "on: button OK", "window: org.kde.kdialog", "program: 1", "width: 900"}.each { |text| file.should contain(text) }
      client.call("session_close")
      client.call("macros").text.should contain(%(t [city="Oslo", password (needed)]))
      client.call("replay", name: "t").text.should contain("needs a value for password")
      done = client.call("replay", name: "t", values: {password: "x", city: "Bergen"})
      done.failed.should be_false
      done.pictures.size.should eq(1)
      client.call("status").text.should contain("exited with status 0")
      client.call("session_close")
      # it stops where the task went another way, and leaves the session open
      File.write(File.join(config, "poltergeist", "macros", "t.yml"), file.sub("on: Go", "on: Stop"))
      failed = client.call("replay", name: "t", values: {password: "x"})
      failed.failed.should be_true
      failed.text.should match(/step \d+ of \d+ \(click .*on=Stop/)
      failed.pictures.size.should eq(1)
      client.call("windows").text.should contain("Third")
    end
  ensure
    ENV.delete("XDG_CONFIG_HOME")
    config.try { |path| FileUtils.rm_rf(path) }
  end

  it "leaves accessibility off when asked to" do
    show = {"sh", "-c", "echo \"[$AT_SPI_BUS_ADDRESS$QT_LINUX_ACCESSIBILITY_ALWAYS_ON]\"; exit 1"}
    nested(accessibility: false) do |client|
      client.call("launch", command: show, wait: 1).text.lines.last.should eq("[]")
      terminal(client, "sleep 60")
      client.call("controls").text.should contain("accessibility off")
    end
    ENV["POLTERGEIST_ACCESSIBILITY"] = "off"
    nested do |client|
      client.call("launch", command: show, wait: 1).text.lines.last.should eq("[]")
      client.call("session_close")
      client.call("session_open", accessibility: true).failed.should be_false
      client.call("launch", command: show, wait: 1).text.lines.last.should_not eq("[]")
    end
  ensure
    ENV.delete("POLTERGEIST_ACCESSIBILITY")
  end

  it "gives up on a program that hangs, and reads it once it is back" do
    pending! "needs kdialog and at-spi2-core" unless Process.find_executable("kdialog") && Poltergeist::MCP::AccessibilityBus.registry
    nested do |client|
      pid = client.call("launch", command: ["kdialog", "--msgbox", "long " * 200]).text[/program (\d+)/, 1].to_i
      label = client.call("controls").text.lines.find!(&.starts_with?("label"))
      label.should contain("…")
      label.size.should be < 260
      Process.signal(Signal::STOP, pid)
      begin
        start = Time.instant
        client.call("controls").text.should contain("did not tell its controls within 3 s")
        start.elapsed.should be_close(3.seconds, 1.second)
      ensure
        Process.signal(Signal::CONT, pid)
      end
      # the dialog may still have been taking its place before
      client.call("controls").text.should contain(label[/"[^"]*"/])
    end
  end

  it "clicks the buttons of a GTK 4 program, which does not tell their places" do
    pending! "needs zenity and at-spi2-core" unless Process.find_executable("zenity") && Poltergeist::MCP::AccessibilityBus.registry
    nested do |client|
      pid = client.call("launch", command: ["zenity", "--entry", "--text=City", "--ok-label=Go"]).text[/program (\d+)/, 1].to_i
      pending! "zenity is not built on GTK 4" unless client.call("controls").text.includes?("at about")
      client.call("input", steps: [{action: "wheel", on: "Go", dy: 1}]).text.should contain("does not tell the exact place")
      client.call("input", steps: [{action: "click", on: "text City"}, {action: "type", text: "Oslo"}, {action: "click", on: "Go"}]).failed.should be_false
      client.call("wait", pid: pid, log: "Oslo", exited: true).failed.should be_false
    end
  end

  it "says when a window reports no controls or lacks the one asked for" do
    nested do |client|
      client.call("controls").text.should contain("no window has the focus")
      terminal(client, "sleep 60")
      client.call("controls").text.should contain("reports no controls")
      client.call("input", steps: [{action: "click", on: "Save"}]).text.should contain("reports no controls")
    end
  end

  it "shows what a program still draws after the input" do
    nested(width: 400, height: 300) do |client|
      terminal(client, "stty -echo; read line; for i in 1 2 3 4 5 6 7 8; do echo step $i; sleep 0.04; done; sleep 60")
      shown = client.call("input", window: "foot", show: "window", steps: [{action: "key", keys: "Return"}])
      shown.text.should_not contain("still changing")
      sleep 500.milliseconds
      shown.pictures.first.should eq(client.call("screenshot", window: "foot").pictures.first)
    end
  end

  it "tells a still window beside a moving one from a moving one" do
    nested(width: 800, height: 300) do |client|
      terminal(client, "sleep 60")
      still = client.call("windows").text[/^\S+(?=:)/]
      terminal(client, "while :; do date +%N; sleep 0.02; done")
      client.call("screenshot", window: still).text.should_not contain("still changing")
      client.call("screenshot").text.should contain("still changing")
    end
  end

  it "maps positions of reduced and zoomed screenshots on a scaled output" do
    nested(width: 800, height: 600) do |client|
      client.call("configure", scale: 2).text.should contain("400x300 at scale 2.0")
      whole = client.call("screenshot", max_size: 200)
      whole.text.should contain("screenshot 1: 200x150, shows 400x300 logical pixels at 0,0")
      whole.pictures.first.width.should eq(200)
      zoom = client.call("screenshot", region: [100, 50, 50, 50], shot: 1)
      zoom.text.should contain("screenshot 2: 200x200, shows 100x100 logical pixels at 200,100")
      outside = client.call("input", shot: 2, steps: [{action: "click", x: 200, y: 10}])
      outside.failed.should be_true
      outside.text.should contain("outside screenshot 2")
    end
  end

  it "names the step that failed and lets go of keys" do
    nested do |client|
      terminal(client, "sleep 60")
      answer = client.call("input", steps: [{action: "key_down", keys: "shift"}, {action: "type", text: "ö"}])
      answer.failed.should be_true
      answer.text.should start_with("step 2 of 2 (type) failed, the ones before it were done: ")
      client.call("input", steps: [{action: "sleep", ms: 1}]).text.should eq("did 1 step")
      client.call("input", steps: [{action: "move", x: 1, y: 1, text: "a"}]).text.should contain("unknown text")
      client.call("input", steps: [{action: "touch", points: [[1, 1]]}]).text.should contain("needs a live session")
    end
  end

  it "does not send keys when no window has the focus" do
    nested do |client|
      client.call("input", steps: [{action: "key", keys: "a"}]).text.should contain("no window has the keyboard focus")
    end
  end

  it "keeps each session's clipboard, bus and display apart" do
    nested do |client|
      client.call("session_open").failed.should be_false
      client.call("windows").text.should contain("several sessions are open")
      client.call("clipboard_write", session: "nested-1", text: "one")
      client.call("clipboard_read", session: "nested-1").texts.last.should eq("one")
      client.call("clipboard_read", session: "nested-2").text.should eq("empty")
      seen = {"nested-1", "nested-2"}.map do |session|
        client.call("launch", session: session, wait: 1,
          command: ["sh", "-c", "echo \"$DBUS_SESSION_BUS_ADDRESS $WAYLAND_DISPLAY [$DISPLAY]\"; exit 1"]).text.lines.last
      end
      seen[0].should_not eq(seen[1])
      seen.each do |line|
        line.should end_with("[]")
        line.should_not contain(ENV["DBUS_SESSION_BUS_ADDRESS"]? || "no bus")
      end
    end
  end

  it "drops files into a window" do
    nested do |client|
      terminal(client, "cat")
      client.call("drop", x: 50, y: 50, paths: [__FILE__]).text.should contain("text/uri-list")
      client.call("drop", x: 50, y: 50, paths: ["/nonexistent"]).text.should contain("no file /nonexistent")
    end
  end

  it "ends the programs and the compositor when the client goes away" do
    pid = 0
    nested { |client| pid = terminal(client, "sleep 60") }
    # it was killed, but may take a moment to go
    deadline = Time.instant + 2.seconds
    while Process.exists?(pid.to_i64) && Time.instant < deadline
      sleep 5.milliseconds
    end
    Process.exists?(pid.to_i64).should be_false
  end

  it "streams a session to the client's interface during another call" do
    nested(width: 400, height: 300) do |client|
      tools = client.request("tools/list")["result"]["tools"].as_a
      tools.select(&.["_meta"]?).map(&.["name"].as_s).should eq(["viewer"])
      client.send({jsonrpc: "2.0", id: "slow", method: "tools/call",
                   params: {name: "wait", arguments: {window: "foot", timeout: 60}}}.to_json)
      path = client.call("viewer").text
      File.info(File.dirname(path)).permissions.value.should eq(0o700)
      UNIXSocket.open(path) do |viewer|
        viewer.puts("watch nested-1")
        first = JSON.parse(viewer.gets || "")
        first["session"].should eq("nested-1")
        first["sessions"][0]["windows"].as_a.should be_empty
        Poltergeist::Harness::Image.read(IO::Memory.new(Base64.decode(first["png"].as_s))).width.should eq(400)
        client.send({jsonrpc: "2.0", method: "notifications/cancelled", params: {requestId: "slow"}}.to_json)
        terminal(client, "sleep 60")
        later = JSON.parse(viewer.gets || "")
        later["revision"].should_not eq(first["revision"])
      end
      answer = IO::Memory.new
      Poltergeist::MCP::Viewer.ask(path, "close nested-1", answer)
      answer.to_s.should eq("closed nested-1\n")
      client.call("windows").text.should contain("no session is open")
    end
  end

  it "survives sessions closing while they are watched" do
    nested(width: 400, height: 300) do |client|
      path = client.call("viewer").text
      viewers = Array.new(4) { UNIXSocket.new(path).tap(&.puts("watch")) }
      viewers.each { |viewer| spawn { viewer.gets_to_end rescue nil } }
      10.times do |i|
        client.call("session_close").text.should start_with("closed")
        # land the next close at another moment of the viewers' looks
        sleep (i * 7).milliseconds
        client.call("session_open", width: 400, height: 300).failed.should be_false
        sleep (500 - i * 3).milliseconds if i.odd?
      end
    end
    # the server ended with the viewers still connected
    sleep 600.milliseconds
  end

  it "listens where the client's interface expects it" do
    path = File.tempname("poltergeist", ".sock")
    ENV["POLTERGEIST_SOCKET"] = path
    nested do
      UNIXSocket.open(path) do |viewer|
        viewer.puts("watch")
        JSON.parse(viewer.gets || "")["session"].should eq("nested-1")
      end
    end
    File.exists?(path).should be_false
  ensure
    ENV.delete("POLTERGEIST_SOCKET")
  end

  it "takes its defaults from the environment" do
    ENV["POLTERGEIST_WIDTH"] = "640"
    ENV["POLTERGEIST_LAYOUT"] = "de"
    ENV["POLTERGEIST_LIVE"] = "off"
    nested do |client|
      client.call("status").text.should contain("640x800 at scale 1.0, layout de")
      client.call("session_open", mode: "live").text.should contain("turned live sessions off")
    end
  ensure
    {"WIDTH", "LAYOUT", "LIVE"}.each { |name| ENV.delete("POLTERGEIST_#{name}") }
  end
end
