require "./spec_helper"

private alias Steps = Poltergeist::Harness::Case::Steps

private def parse_all(text : String) : Array(Poltergeist::Harness::Case)
  subject = TestTerminal.new
  Poltergeist::Harness::Case.parse(text, "/cases/cases.yml", subject.keys + ["set"]).tap &.each { |test| subject.check(test) }
end

# Parses *keys*, the indented keys of one case named demo.
private def parse(keys : String) : Poltergeist::Harness::Case
  parse_all("demo:\n#{keys}").first
end

private def options(keys : String) : Poltergeist::Harness::Terminal::Options
  TestTerminal.new.options(parse(keys))
end

private def error_of(text : String) : String
  expect_raises(Poltergeist::Harness::Case::Error) { parse_all(text) }.message.to_s
end

describe Poltergeist::Harness::Case do
  it "reads the keys and uses defaults for the rest" do
    c = parse(<<-YAML)
        # comment
        size: 40x8
        set:
          - terminal.scrollback=10
          - 'links.opener=sh -c ''echo: $0'''
        run: echo hi
        steps:
          - settle
      YAML
    {c.name, c.x, c.y, c.timeout}.should eq({"demo", 100, 100, 30.seconds})
    c.path.should eq("/cases/cases.yml")
    c.goldens.should eq("/cases/goldens/demo")
    c.goldens("sway").should eq("/cases/goldens/sway/demo")
    c.steps.should eq([Steps::Settle.new(9)] of Poltergeist::Harness::Case::Step)
    c.modes.should be_empty
    set = c.field?("set").should_not be_nil
    set.items.should eq([Poltergeist::Harness::Case::Item.new("terminal.scrollback=10", 5),
                         Poltergeist::Harness::Case::Item.new("links.opener=sh -c 'echo: $0'", 6)])
    set.error("bad", set.items[1]).message.should eq("/cases/cases.yml:6: bad")
    c.field?("font").should be_nil
    c.resolve("fonts/x.ttf").should eq("/cases/fonts/x.ttf")
  end

  it "reads the terminal options with their defaults" do
    options("  size: 40x8\n  run: echo hi\n").should eq(Poltergeist::Harness::Terminal::Options.new(40, 8, "/cases/fonts/Default.ttf", "echo hi"))
    options("  steps: []\n").should eq(Poltergeist::Harness::Terminal::Options.new(80, 24, "/cases/fonts/Default.ttf", "exec sleep infinity"))
  end

  it "reads a multi-line run" do
    options("  run: |\n    echo a\n    echo b\n").command.should eq("echo a\necho b\n")
  end

  it "finds a mode's own golden, else the shared one" do
    dir = File.join(Dir.tempdir, "poltergeist-goldens-#{Process.pid}")
    begin
      Dir.mkdir_p(File.join(dir, "goldens", "demo"))
      Dir.mkdir_p(File.join(dir, "goldens", "kde", "demo"))
      File.write(File.join(dir, "goldens", "demo", "a.png"), "")
      File.write(File.join(dir, "goldens", "demo", "b.png"), "")
      File.write(File.join(dir, "goldens", "kde", "demo", "b.png"), "")
      c = Poltergeist::Harness::Case.parse("demo:\n  steps: [settle]\n", File.join(dir, "cases.yml")).first
      c.golden("a", "kde").should eq(File.join(dir, "goldens", "demo", "a.png"))
      c.golden("b", "kde").should eq(File.join(dir, "goldens", "kde", "demo", "b.png"))
      c.golden("b", "sway").should eq(File.join(dir, "goldens", "demo", "b.png"))
      c.golden("c", "sway").should eq(File.join(dir, "goldens", "sway", "demo", "c.png"))
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "resolves font files against the cases file" do
    options("  font: Iosevka:style=Medium\n").font.should eq("Iosevka:style=Medium")
    options("  font: fonts/Other.ttf\n").font.should eq("/cases/fonts/Other.ttf")
    options("  font: /usr/share/fonts/x.ttf\n").font.should eq("/usr/share/fonts/x.ttf")
    options("  font: ~/x.ttf\n").font.should eq("~/x.ttf")
  end

  it "reads the modes a case runs in, as a list or a string" do
    parse("  modes: [kde, sway]\n").modes.should eq(["kde", "sway"])
    parse("  modes: sway\n").modes.should eq(["sway"])
    error_of("demo:\n  modes: []\n").should contain("modes wants MODE...")
    error_of("demo:\n  modes: [wayland]\n").should contain("unknown mode wayland")
  end

  it "keeps the cases in the file's order" do
    parse_all("b:\n  size: 10x2\na: {}\nc: {}\n").map(&.name).should eq(["b", "a", "c"])
    parse_all("").should be_empty
    parse_all("# only a comment\n").should be_empty
  end

  it "parses every step with its line in the file" do
    c = parse(<<-'YAML')
        steps:
          - expect done
          - type a\tb\n
          - key ctrl+shift+c Return
          - press Shift_L
          - release Shift_L
          - move 10 20
          - click right 2
          - click 3
          - down middle
          - up
          - drag 1 2 3 4
          - scroll -3 1
          - sleep 50
          - settle
          - blinks
          - steady 900
          - shoot out tolerance=4 pixels=10 mask=0,0,5,6
          - clipboard x y
          - copy z
          - resize 300 200
          - title hello
          - close
          - exit 3
          - 'type a: b #c'
          - see an error dialog
          - point the Save button
          - click on the OK button
          - click right 2 on a\tb
          - window maximized
          - unfocus
          - attention
          - swipe -200 5
          - preedit ni hao
          - commit 你好
          - changes 300
          - reserved bottom
          - free-focus
          - focus
      YAML
    c.steps.should eq([
      Steps::Expect.new(3, "done"),
      Steps::Type.new(4, "a\tb\n"),
      Steps::Key.new(5, ["ctrl+shift+c", "Return"]),
      Steps::Hold.new(6, "Shift_L", true),
      Steps::Hold.new(7, "Shift_L", false),
      Steps::Move.new(8, 10, 20),
      Steps::Click.new(9, "right", 2, nil),
      Steps::Click.new(10, "left", 3, nil),
      Steps::Button.new(11, "middle", true),
      Steps::Button.new(12, "left", false),
      Steps::Drag.new(13, 1, 2, 3, 4, "left"),
      Steps::Scroll.new(14, -3, 1),
      Steps::Sleep.new(15, 50.milliseconds),
      Steps::Settle.new(16),
      Steps::Blinks.new(17, 2000.milliseconds),
      Steps::Steady.new(18, 900.milliseconds),
      Steps::Shoot.new(19, "out", 4, 10, [Poltergeist::Harness::Rect.new(0, 0, 5, 6)]),
      Steps::Clipboard.new(20, "x y"),
      Steps::Copy.new(21, "z"),
      Steps::Resize.new(22, 300, 200),
      Steps::Title.new(23, "hello"),
      Steps::Close.new(24),
      Steps::Exit.new(25, 3),
      Steps::Type.new(26, "a: b #c"),
      Steps::See.new(27, "an error dialog"),
      Steps::Point.new(28, "the Save button"),
      Steps::Click.new(29, "left", 1, "the OK button"),
      Steps::Click.new(30, "right", 2, "a\tb"),
      Steps::WindowState.new(31, "maximized"),
      Steps::Unfocus.new(32),
      Steps::Attention.new(33),
      Steps::Swipe.new(34, -200, 5),
      Steps::Preedit.new(35, "ni hao"),
      Steps::Commit.new(36, "你好"),
      Steps::Changes.new(37, 300.milliseconds),
      Steps::Reserved.new(38, "bottom"),
      Steps::FreeFocus.new(39),
      Steps::Focus.new(40),
    ] of Poltergeist::Harness::Case::Step)
  end

  it "rejects bad files, names and keys with their line" do
    error_of("- a\n").should eq("/cases/cases.yml:1: a cases file maps case names to cases")
    error_of("a:\n  size: [1\n").should start_with("/cases/cases.yml: ")
    error_of("a:\n  size: 10x2\na:\n").should eq("/cases/cases.yml:3: duplicate case a")
    error_of("a/b:\n").should eq("/cases/cases.yml:1: bad case name a/b")
    error_of("a: x\n").should eq("/cases/cases.yml:1: case a wants a mapping")
    error_of("a:\n  size: 10x2\n  size: 20x2\n").should eq("/cases/cases.yml:3: duplicate key size")
    error_of("a:\n  header: x\n").should eq("/cases/cases.yml:2: unknown key header")
    error_of("a:\n  steps: {x: 1}\n").should eq("/cases/cases.yml:2: steps wants a string or a list")
  end

  it "rejects bad steps and arguments with their line" do
    error_of("a:\n  steps:\n    - settle\n    - jump\n").should eq("/cases/cases.yml:4: unknown command jump")
    error_of("a:\n  steps:\n    - size 10x10\n").should eq("/cases/cases.yml:3: unknown command size")
    error_of("a:\n  steps:\n    - window tall\n").should start_with("/cases/cases.yml:3: ")
    error_of("a:\n  steps:\n    - type a: b\n").should contain(":3: not a string; quote text")
    error_of("a:\n  size: 10\n").should eq("/cases/cases.yml:2: size wants COLSxROWS")
    error_of("a:\n  steps: [click wheel 2]\n").should contain("click wants")
    error_of("a:\n  steps: [click left 2 3]\n").should contain("click wants")
    error_of("a:\n  steps: [click on]\n").should contain("click wants")
    error_of("a:\n  steps: [see]\n").should contain("see wants TEXT")
    error_of("a:\n  steps: [move 1 x]\n").should contain("x is not a number")
    error_of("a:\n  steps: [shoot ../x]\n").should contain("bad shot name")
    error_of("a:\n  steps:\n    - shoot x mask=1,2\n").should contain("mask wants X,Y,W,H")
    error_of("a:\n  run: ''\n").should eq("/cases/cases.yml:2: run wants COMMAND")
  end

  it "unescapes text" do
    Poltergeist::Harness::Case.unescape("a\\nb\\e\\x41\\u{20AC}\\s\\\\").should eq("a\nb\eA€ \\")
  end
end
