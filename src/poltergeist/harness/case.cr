require "yaml"
require "./image"

# One test case of a cases file: where its window goes, its time limit,
# the modes it runs in, its steps and the keys the `Subject` declared.
class Poltergeist::Harness::Case
  # Raised for a cases file that cannot be read or parsed.
  class Error < Exception
  end

  # One value of a `Field`, at *line* of the cases file.
  record Item, text : String, line : Int32

  # The value of a key a `Subject` declared: a string or a list of them.
  record Field, key : String, items : Array(Item), path : String, line : Int32 do
    # Returns the items joined by spaces.
    def text : String
      items.join(' ', &.text)
    end

    # Returns an `Error` with *message*, prefixed with the location of
    # *item*, or of the key when *item* is nil.
    def error(message : String, item : Item? = nil) : Error
      Error.new("#{path}:#{item.try(&.line) || line}: #{message}")
    end
  end

  # :nodoc:
  module Steps
    record Expect, line : Int32, text : String
    record Type, line : Int32, text : String
    record Key, line : Int32, combos : Array(String)
    record Hold, line : Int32, key : String, down : Bool
    record Move, line : Int32, x : Int32, y : Int32
    record Click, line : Int32, button : String, count : Int32, target : String?
    record Button, line : Int32, button : String, down : Bool
    record Drag, line : Int32, x1 : Int32, y1 : Int32, x2 : Int32, y2 : Int32, button : String
    record Scroll, line : Int32, dy : Int32, dx : Int32
    record Swipe, line : Int32, dy : Int32, dx : Int32
    record Preedit, line : Int32, text : String
    record Commit, line : Int32, text : String
    record Sleep, line : Int32, time : Time::Span
    record Settle, line : Int32
    record Blinks, line : Int32, time : Time::Span
    record Steady, line : Int32, time : Time::Span
    record Changes, line : Int32, time : Time::Span
    record Shoot, line : Int32, name : String, tolerance : Int32, pixels : Int32, masks : Array(Rect)
    record Clipboard, line : Int32, text : String
    record Copy, line : Int32, text : String
    record Resize, line : Int32, width : Int32, height : Int32
    record Title, line : Int32, text : String
    record WindowState, line : Int32, state : String
    record Unfocus, line : Int32
    record FreeFocus, line : Int32
    record Focus, line : Int32
    record Attention, line : Int32
    record Reserved, line : Int32, edge : String
    record Close, line : Int32
    record Exit, line : Int32, code : Int32?
    record See, line : Int32, text : String
    record Point, line : Int32, text : String
  end

  # :nodoc:
  alias Step = Steps::Expect | Steps::Type | Steps::Key | Steps::Hold | Steps::Move | Steps::Click |
               Steps::Button | Steps::Drag | Steps::Scroll | Steps::Swipe | Steps::Preedit | Steps::Commit | Steps::Sleep | Steps::Settle | Steps::Blinks | Steps::Steady | Steps::Changes | Steps::Shoot |
               Steps::Clipboard | Steps::Copy | Steps::Resize | Steps::Title | Steps::WindowState | Steps::Unfocus | Steps::FreeFocus | Steps::Focus | Steps::Attention | Steps::Reserved | Steps::Close | Steps::Exit |
               Steps::See | Steps::Point

  # :nodoc:
  # The modes a case can run in.
  MODES = {"kde", "sway"}

  private BUTTONS = {"left", "middle", "right"}
  # The keys every case takes besides `steps` and the subject's keys.
  private HEADERS = {"at", "timeout", "modes", "layout"}
  private alias Node = YAML::Nodes::Node

  getter name : String
  # Returns the path of the cases file.
  getter path : String
  # :nodoc:
  getter x : Int32 = 100
  # :nodoc:
  getter y : Int32 = 100
  getter timeout : Time::Span = 30.seconds
  # Returns the modes the case runs in; empty for every mode.
  getter modes = [] of String
  # Returns the keyboard layout the case types with, nil for the mode's.
  getter layout : String?
  # Returns the variant of `#layout`, nil for its default.
  getter variant : String?
  # :nodoc:
  getter steps = [] of Step
  @fields = {} of String => Field

  # :nodoc:
  def initialize(@path : String, @name : String, @keys : Array(String))
  end

  # Returns the field of the declared *key*, nil when the case lacks it.
  def field?(key : String) : Field?
    @fields[key]?
  end

  # Returns *path* made absolute against the cases file's directory.
  def resolve(path : String) : String
    File.expand_path(path, File.dirname(@path), home: true)
  end

  # :nodoc:
  # Returns the directory holding the golden screenshots of this case
  # that all modes share.
  def goldens : String
    File.join(File.dirname(@path), "goldens", @name)
  end

  # :nodoc:
  # Returns the directory holding the golden screenshots of this case in
  # *mode*.
  def goldens(mode : String) : String
    File.join(File.dirname(@path), "goldens", mode, @name)
  end

  # :nodoc:
  # Returns the golden of the shot *name* in *mode*: the mode's own when
  # it exists, else the shared one.
  def golden(name : String, mode : String) : String
    own = File.join(goldens(mode), "#{name}.png")
    shared = File.join(goldens, "#{name}.png")
    File.exists?(own) || !File.exists?(shared) ? own : shared
  end

  # :nodoc:
  # Returns the cases of the cases file *path*, in the file's order; a case
  # takes the keys *keys* besides the built-in ones.
  def self.read(path : String, keys : Array(String) = [] of String) : Array(Case)
    parse(File.read(path), path, keys)
  rescue ex : File::Error
    raise Error.new("#{path}: #{ex.message}")
  end

  # :nodoc:
  # Returns the cases of *text*, a cases file read from *path*.
  def self.parse(text : String, path : String, keys : Array(String) = [] of String) : Array(Case)
    root = begin
      YAML::Nodes.parse(text).nodes.first?
    rescue ex : YAML::ParseException
      raise Error.new("#{path}: #{ex.message}")
    end
    cases = [] of Case
    return cases if root.nil? || empty?(root)
    unless root.is_a?(YAML::Nodes::Mapping)
      raise Error.new("#{path}:#{root.start_line}: a cases file maps case names to cases")
    end
    names = Set(String).new
    root.each do |key, value|
      name = located(path, key) do
        n = text(key)
        raise Error.new("bad case name #{n}") unless n.matches?(/\A[\w.-]+\z/)
        raise Error.new("duplicate case #{n}") unless names.add?(n)
        raise Error.new("case #{n} wants a mapping") unless value.is_a?(YAML::Nodes::Mapping)
        n
      end
      c = new(path, name, keys)
      c.load(value.as(YAML::Nodes::Mapping))
      cases << c
    end
    cases
  end

  protected def load(mapping : YAML::Nodes::Mapping) : Nil
    keys = Set(String).new
    mapping.each do |key, value|
      field = Case.located(@path, key) do
        k = Case.text(key)
        raise Error.new("unknown key #{k}") unless k == "steps" || HEADERS.includes?(k) || @keys.includes?(k)
        raise Error.new("duplicate key #{k}") unless keys.add?(k)
        k
      end
      items = Case.located(@path, value) { Case.items(value, field) }
      case field
      when "steps"
        items.each { |item| Case.located(@path, item) { @steps << step(Case.text(item), item.start_line) } }
      when .in?(HEADERS)
        Case.located(@path, value) do
          rest = items.map { |item| Case.text(item) }.join(' ')
          header_line(field, rest.split)
        end
      else
        texts = items.map { |item| Case.located(@path, item) { Item.new(Case.text(item), item.start_line) } }
        @fields[field] = Field.new(field, texts, @path, value.start_line)
      end
    end
  end

  # Runs the block; prefixes the message of an `Error` it raises with
  # *path* and the line of *node*.
  protected def self.located(path : String, node : Node, &)
    yield
  rescue ex : Error | ArgumentError
    raise Error.new("#{path}:#{node.start_line}: #{ex.message}")
  end

  # The items of *node*, the value of the key *field*: the node itself
  # when it is a string, none when it is empty.
  protected def self.items(node : Node, field : String) : Array(Node)
    case node
    when YAML::Nodes::Sequence then node.nodes
    when YAML::Nodes::Scalar   then empty?(node) ? [] of Node : [node] of Node
    else                            raise Error.new("#{field} wants a string or a list")
    end
  end

  protected def self.text(node : Node) : String
    return node.value if node.is_a?(YAML::Nodes::Scalar)
    raise Error.new("not a string; quote text that holds \": \" or \" #\"")
  end

  private def self.empty?(node : Node) : Bool
    node.is_a?(YAML::Nodes::Scalar) && node.value.empty? && node.style.plain?
  end

  private def header_line(command : String, args : Array(String)) : Nil
    case command
    when "timeout"
      raise Error.new("timeout wants SECONDS") unless args.size == 1
      @timeout = Case.positive(args[0]).seconds
    when "modes"
      raise Error.new("modes wants MODE...") if args.empty?
      args.each { |mode| raise Error.new("unknown mode #{mode}") unless MODES.includes?(mode) }
      @modes = args
    when "layout"
      raise Error.new("layout wants LAYOUT [VARIANT]") unless 1 <= args.size <= 2
      @layout = args[0]
      @variant = args[1]?
    when "at"
      raise Error.new("at wants X Y") unless args.size == 2
      @x = Case.int(args[0])
      @y = Case.int(args[1])
    end
  end

  # The words of a step line: its command, the rest of the line and the
  # rest split into arguments.
  private record Words, command : String, usage : String, rest : String, args : Array(String), line : Int32 do
    # Returns the error for a step that does not match its usage.
    def usage_error : Error
      Error.new("#{command} wants #{usage}")
    end

    # Returns the rest of the line with its escapes decoded.
    def text : String
      Case.unescape(rest)
    end

    # Returns the argument at *index* as a number.
    def int(index : Int32) : Int32
      Case.int(args[index])
    end

    # Returns the argument at *index* as a number, nil when it is absent.
    def int?(index : Int32) : Int32?
      args[index]?.try { |arg| Case.int(arg) }
    end

    # Returns the argument at *index* as a positive number.
    def positive(index : Int32) : Int32
      Case.positive(args[index])
    end

    # Returns the argument at *index* as a mouse button, `left` when it is
    # absent.
    def button(index : Int32) : String
      Case.button(args[index]? || "left")
    end
  end

  # How a step command is written: the number of arguments it takes, its
  # usage and how its step is built.
  private struct Syntax
    def initialize(@arity : Range(Int32, Int32) | Range(Int32, Nil) = (0..), @usage : String = "", &@build : Words -> Step)
    end

    # Returns the step of *command* with the arguments *rest*.
    def parse(command : String, rest : String, line : Int32) : Step
      words = Words.new(command, @usage, rest, rest.split, line)
      raise words.usage_error unless @arity.includes?(words.args.size)
      @build.call(words)
    end
  end

  private STEPS = {
    "expect"     => Syntax.new(1.., "TEXT") { |words| Steps::Expect.new(words.line, words.text) },
    "type"       => Syntax.new(1.., "TEXT") { |words| Steps::Type.new(words.line, words.text) },
    "key"        => Syntax.new(1.., "COMBO...") { |words| Steps::Key.new(words.line, words.args) },
    "press"      => Syntax.new(1..1, "KEY") { |words| Steps::Hold.new(words.line, words.args[0], true) },
    "release"    => Syntax.new(1..1, "KEY") { |words| Steps::Hold.new(words.line, words.args[0], false) },
    "move"       => Syntax.new(2..2, "X Y") { |words| Steps::Move.new(words.line, words.int(0), words.int(1)) },
    "click"      => Syntax.new(0.., "[BUTTON] [COUNT] [on TEXT]") { |words| click(words) },
    "down"       => Syntax.new(0..1, "[BUTTON]") { |words| Steps::Button.new(words.line, words.button(0), true) },
    "up"         => Syntax.new(0..1, "[BUTTON]") { |words| Steps::Button.new(words.line, words.button(0), false) },
    "drag"       => Syntax.new(4..5, "X1 Y1 X2 Y2 [BUTTON]") { |words| drag(words) },
    "scroll"     => Syntax.new(1..2, "DY [DX]") { |words| Steps::Scroll.new(words.line, words.int(0), words.int?(1) || 0) },
    "swipe"      => Syntax.new(1..2, "DY [DX]") { |words| Steps::Swipe.new(words.line, words.int(0), words.int?(1) || 0) },
    "preedit"    => Syntax.new { |words| Steps::Preedit.new(words.line, words.text) },
    "commit"     => Syntax.new { |words| Steps::Commit.new(words.line, words.text) },
    "sleep"      => Syntax.new(1..1, "MS") { |words| Steps::Sleep.new(words.line, words.int(0).milliseconds) },
    "settle"     => Syntax.new { |words| Steps::Settle.new(words.line) },
    "blinks"     => Syntax.new(0..1, "[MS]") { |words| Steps::Blinks.new(words.line, (words.int?(0) || 2000).milliseconds) },
    "steady"     => Syntax.new(0..1, "[MS]") { |words| Steps::Steady.new(words.line, (words.int?(0) || 1500).milliseconds) },
    "changes"    => Syntax.new(0..1, "[MS]") { |words| Steps::Changes.new(words.line, (words.int?(0) || 1000).milliseconds) },
    "see"        => Syntax.new(1.., "TEXT") { |words| Steps::See.new(words.line, words.text) },
    "point"      => Syntax.new(1.., "TEXT") { |words| Steps::Point.new(words.line, words.text) },
    "shoot"      => Syntax.new(1.., "NAME [tolerance=N] [pixels=N] [mask=X,Y,W,H]...") { |words| shoot(words) },
    "clipboard"  => Syntax.new { |words| Steps::Clipboard.new(words.line, words.text) },
    "copy"       => Syntax.new { |words| Steps::Copy.new(words.line, words.text) },
    "resize"     => Syntax.new(2..2, "WIDTH HEIGHT") { |words| Steps::Resize.new(words.line, words.positive(0), words.positive(1)) },
    "title"      => Syntax.new { |words| Steps::Title.new(words.line, words.text) },
    "window"     => Syntax.new(1..1, "normal|maximized|fullscreen|minimized") { |words| window_state(words) },
    "unfocus"    => Syntax.new { |words| Steps::Unfocus.new(words.line) },
    "free-focus" => Syntax.new { |words| Steps::FreeFocus.new(words.line) },
    "focus"      => Syntax.new { |words| Steps::Focus.new(words.line) },
    "attention"  => Syntax.new { |words| Steps::Attention.new(words.line) },
    "reserved"   => Syntax.new(1..1, "top|right|bottom|left|none") { |words| reserved(words) },
    "close"      => Syntax.new { |words| Steps::Close.new(words.line) },
    "exit"       => Syntax.new(0..1, "[CODE]") { |words| Steps::Exit.new(words.line, words.int?(0)) },
  }

  private EDGES = %w(top right bottom left none)

  private def self.reserved(words : Words) : Step
    edge = words.args[0]
    raise words.usage_error unless EDGES.includes?(edge)
    Steps::Reserved.new(words.line, edge)
  end

  private def step(text : String, line : Int32) : Step
    command, _, rest = text.strip.partition(/\s+/)
    syntax = STEPS[command]? || raise Error.new("unknown command #{command}")
    syntax.parse(command, rest, line)
  end

  private def self.click(words : Words) : Step
    on = words.args.index("on")
    args = on ? words.args[0, on] : words.args
    raise words.usage_error if args.size > 2 || on == words.args.size - 1
    button = args.first?.try { |name| BUTTONS.includes?(name) ? name : nil }
    raise words.usage_error if args.size == 2 && button.nil?
    count = (button ? args[1]? : args[0]?).try { |text| positive(text) } || 1
    target = on.try { |index| unescape(words.rest.split(/\s+/, index + 2).last) }
    Steps::Click.new(words.line, button || "left", count, target)
  end

  private WINDOW_STATES = {"normal", "maximized", "fullscreen", "minimized"}

  private def self.window_state(words : Words) : Step
    state = words.args[0]
    raise words.usage_error unless WINDOW_STATES.includes?(state)
    Steps::WindowState.new(words.line, state)
  end

  private def self.drag(words : Words) : Step
    Steps::Drag.new(words.line, words.int(0), words.int(1), words.int(2), words.int(3), words.button(4))
  end

  private def self.shoot(words : Words) : Step
    name = words.args[0]
    raise Error.new("bad shot name #{name}") unless name.matches?(/\A[\w.-]+\z/)
    tolerance = 0
    pixels = 0
    masks = [] of Rect
    words.args[1..].each do |opt|
      key, sep, value = opt.partition('=')
      raise Error.new("bad shoot option #{opt}") if sep.empty?
      case key
      when "tolerance" then tolerance = int(value)
      when "pixels"    then pixels = int(value)
      when "mask"
        n = value.split(',').map { |v| int(v) }
        raise Error.new("mask wants X,Y,W,H") unless n.size == 4
        masks << Rect.new(n[0], n[1], n[2], n[3])
      else
        raise Error.new("unknown shoot option #{key}")
      end
    end
    Steps::Shoot.new(words.line, name, tolerance, pixels, masks)
  end

  protected def self.button(name : String) : String
    BUTTONS.includes?(name) ? name : raise Error.new("unknown button #{name}")
  end

  protected def self.int(text : String) : Int32
    text.to_i32? || raise Error.new("#{text} is not a number")
  end

  protected def self.positive(text : String) : Int32
    value = int(text)
    raise Error.new("#{text} is not positive") unless value > 0
    value
  end

  # :nodoc:
  # Decodes `\n \r \t \e \s \\ \xHH \u{H...}` in *text*.
  def self.unescape(text : String) : String
    text.gsub(/\\(x[0-9a-fA-F]{2}|u\{[0-9a-fA-F]{1,6}\}|.)/) do |_, match|
      e = match[1]
      case e[0]
      when 'n'  then "\n"
      when 'r'  then "\r"
      when 't'  then "\t"
      when 'e'  then "\e"
      when 's'  then " "
      when '\\' then "\\"
      when 'x'  then e[1..].to_i(16).chr.to_s
      when 'u'
        raise Error.new("\\u wants {HEX}") if e.size == 1
        n = e[2..-2].to_i(16)
        raise Error.new("bad escape \\#{e}") if n > 0x10FFFF || 0xD800 <= n <= 0xDFFF
        n.chr.to_s
      else
        raise Error.new("unknown escape \\#{e}")
      end
    end
  end
end
