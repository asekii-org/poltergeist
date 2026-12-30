require "../spec_helper"
require "../../src/poltergeist/mcp"

private def eventually(&) : Bool
  deadline = Time.instant + 5.seconds
  until yield
    return false if Time.instant >= deadline
    sleep 20.milliseconds
  end
  true
end

describe Poltergeist::MCP::Reaper do
  it "ends the processes and deletes the folder of a server that was killed" do
    pending! "needs sway, foot, dbus-daemon and setsid" unless {"sway", "foot", "dbus-daemon", "setsid"}.all? { |name| Process.find_executable(name) }
    binary = File.tempname("poltergeist-spec-server")
    built = Process.run("crystal", ["build", "src/poltergeist/mcp/main.cr", "-o", binary], error: Process::Redirect::Inherit)
    built.success?.should be_true
    tmp = File.tempname("reaped")
    Dir.mkdir(tmp)
    server = Process.new(binary, env: {"TMPDIR" => tmp}, input: Process::Redirect::Pipe, output: Process::Redirect::Pipe)
    call = ->(name : String, arguments : Hash(String, Array(String))) do
      server.input.puts({jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: name, arguments: arguments}}.to_json)
      server.input.flush
      JSON.parse(server.output.gets || "")["result"]["content"][0]["text"].as_s
    end
    call.call("session_open", {} of String => Array(String))
    program = call.call("launch", {"command" => ["foot", "sleep", "60"]})[/program (\d+)/, 1].to_i64
    folders = Dir.children(tmp)
    folders.size.should be >= 2
    children = Dir.children("/proc").compact_map(&.to_i64?).select do |pid|
      File.read("/proc/#{pid}/stat").rpartition(") ")[2].split[1].to_i64 == server.pid
    rescue File::Error
      false
    end
    children.should contain(program)
    children.size.should be >= 3
    server.signal(Signal::KILL)
    server.wait
    eventually { children.none? { |pid| Process.exists?(pid) } }.should be_true
    eventually { Dir.children(tmp).none? { |name| folders.includes?(name) } }.should be_true
  ensure
    binary.try { |path| File.delete?(path) }
    tmp.try { |path| FileUtils.rm_rf(path) }
  end

  it "sweeps the folders of processes that are gone, and nothing else" do
    dir = File.tempname("sweep")
    Dir.mkdir(dir)
    gone = Process.new("true").tap(&.wait).pid
    old = {"20261230-#{gone}-1abcpoltergeist", "20261230-#{gone}-2defpoltergeist-mcp"}
    kept = {"20261230-#{Process.pid}-1abcpoltergeist", "20261230-#{gone}-1abcother", "poltergeist", "my-poltergeist"}
    (old + kept).each { |name| Dir.mkdir(File.join(dir, name)) }
    File.symlink("/", File.join(dir, "20261230-#{gone}-3ghipoltergeist"))
    Poltergeist::MCP::Reaper.sweep(dir)
    Dir.children(dir).to_set.should eq(kept.to_set << "20261230-#{gone}-3ghipoltergeist")
  ensure
    dir.try { |path| FileUtils.rm_rf(path) }
  end
end
