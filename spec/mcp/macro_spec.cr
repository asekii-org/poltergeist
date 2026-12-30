require "../spec_helper"
require "../../src/poltergeist/mcp"

private alias Macro = Poltergeist::MCP::Macro

private def folder(&)
  path = File.tempname("macros")
  Dir.mkdir(path)
  before = ENV["XDG_CONFIG_HOME"]?
  ENV["XDG_CONFIG_HOME"] = path
  begin
    yield path
  ensure
    ENV["XDG_CONFIG_HOME"] = before
    FileUtils.rm_rf(path)
  end
end

private def args(**given) : Macro::Arguments
  JSON.parse(given.to_json).as_h
end

describe Macro do
  it "reads what it wrote" do
    folder do |path|
      steps = [
        Macro::Step.new("launch", args(command: ["sh", "-c", "echo 'a: b' # c"], env: {"A" => "1"})),
        Macro::Step.new("click", args(on: "Yes")),
        Macro::Step.new("input", args(window: "true", steps: [{action: "type", text: "{{city}}\n"}, {action: "key", keys: "Return"}])),
        Macro::Step.new("click", args(x: 3, y: -4.5, mods: ["shift"])),
        Macro::Step.new("wait", args(exited: true, program: 1, log: "no", timeout: 2.5)),
      ]
      made = Macro.new("a-1", "does: it", args(width: 640, layout: "us"), {"city" => "Oslo", "key" => nil}, steps)
      file = made.write(Macro::Scope::User)
      file.should eq(File.join(path, "poltergeist", "macros", "a-1.yml"))
      read = Macro.find("a-1")
      {read.name, read.description, read.session, read.values, read.steps}.should eq({"a-1", "does: it", made.session, made.values, steps})
      Macro.files.should contain(file)
      expect_raises(Poltergeist::MCP::Failure, /exists/) { made.write(Macro::Scope::User) }
      made.write(Macro::Scope::User, overwrite: true).should eq(file)
    end
  end

  it "takes a file as people write it" do
    path = File.tempname("macro", ".yml")
    File.write(path, "steps:\n  - click: {on: Yes}\n  - key: {keys: 1}\n  - wait: {control: No, timeout: 1}\n  - screenshot:\n")
    steps = Macro.find(path).steps
    steps.map(&.args).should eq([args(on: "Yes"), args(keys: 1), args(control: "No", timeout: 1), Macro::Arguments.new])
  ensure
    path.try { |file| File.delete?(file) }
  end

  it "says what is wrong with a file" do
    path = File.tempname("macro", ".yml")
    {"[1]" => "is a mapping", "step: []" => "unknown key step", "values: {a: b}" => "no steps",
     "steps: [click]" => "step 1 is not one action", "steps: [{click: 5}]" => "must be a mapping", "steps: [" => "line"}.each do |text, reason|
      File.write(path, text)
      expect_raises(Poltergeist::MCP::Failure, reason) { Macro.read(path) }
    end
    expect_raises(Poltergeist::MCP::Failure, /no macro "nope"/) { Macro.find("nope") }
    expect_raises(Poltergeist::MCP::Failure, /macro names/) { Macro.new("../x", "", args, {} of String => String?, [] of Macro::Step) }
  ensure
    path.try { |file| File.delete?(file) }
  end

  it "replays from the command line" do
    pending! "needs sway and dbus-daemon" unless {"sway", "dbus-daemon"}.all? { |name| Process.find_executable(name) }
    binary = File.tempname("poltergeist-spec-replay")
    Process.run("crystal", ["build", "src/poltergeist/mcp/main.cr", "-o", binary], error: Process::Redirect::Inherit).success?.should be_true
    folder do |path|
      steps = [
        Macro::Step.new("launch", args(command: ["sh", "-c", "echo got {{word}}"], wait: 0)),
        Macro::Step.new("wait", args(program: 1, log: "got yes", exited: true, timeout: 0.5)),
      ]
      Macro.new("m", "", args(width: 300, height: 200), {"word" => "yes", "key" => nil}, steps).write(Macro::Scope::User)
      Macro.new("own", "", args(mode: "live"), {} of String => String?, steps).write(Macro::Scope::User)
      run = ->(given : Array(String)) do
        output = IO::Memory.new
        status = Process.run(binary, given, output: output, error: output)
        {status.exit_code, output.to_s}
      end
      status, text = run.call(["replay", "m", "-v", "key=1", "--shot", File.join(path, "end.png")])
      status.should eq(0)
      text.lines.first.should eq(%(1/2 launch command=["sh","-c","echo got {{word}}"] wait=0))
      text.lines.last.should match(/\Am: did all 2 steps in \d+\.\d s\z/)
      File.exists?(File.join(path, "end.png")).should be_true
      status, text = run.call(["replay", "m", "-v", "key=1", "-v", "word=no"])
      status.should eq(1)
      text.should contain("step 2 of 2 (wait program=1 log=got yes exited=true timeout=0.5) failed: timed out")
      run.call(["replay", "m"]).should eq({1, "m needs a value for key\n"})
      run.call(["replay", "own"])[0].should eq(2)
      run.call(["replay", "own", "--live"])[1].should contain("pass --yes")
      run.call(["replay", "m", "--nope"])[0].should eq(2)
      run.call(["macros"])[1].should contain(%(m [word="yes", key (needed)] — 2 steps))
    end
  ensure
    binary.try { |file| File.delete?(file) }
  end

  it "fills in values, given before default before asked" do
    made = Macro.new("m", "", Macro::Arguments.new, {"a" => "1", "b" => "2", "c" => nil}, [] of Macro::Step)
    filled = made.fill({"b" => "3"}) { |key| "asked #{key}" }
    filled.should eq({"a" => "1", "b" => "3", "c" => "asked c"})
    Macro.insert(args(text: "{{a}}{{b}} {{other}}", list: ["{{c}}"], n: 1), filled).should eq(args(text: "13 {{other}}", list: ["asked c"], n: 1))
    expect_raises(Poltergeist::MCP::Failure, /needs a value for c/) { made.fill({} of String => String) { } }
    expect_raises(Poltergeist::MCP::Failure, /has no value d/) { made.fill({"d" => "x"}) { } }
  end
end
