require "../harness/dbus"
require "../harness/image"
require "./tool"

# :nodoc:
# Reads the controls that programs report over AT-SPI, the interface screen
# readers use: their names, roles, states and places.
class Poltergeist::MCP::Accessibility
  alias DBus = Harness::DBus
  alias Ref = {String, String}

  # The bits of an AT-SPI state set that matter here.
  @[Flags]
  enum State : UInt64
    Active    = 1_u64 << 1
    Checked   = 1_u64 << 4
    Enabled   = 1_u64 << 8
    Expanded  = 1_u64 << 10
    Focused   = 1_u64 << 12
    Pressed   = 1_u64 << 20
    Selected  = 1_u64 << 23
    Sensitive = 1_u64 << 24
    Showing   = 1_u64 << 25
  end

  # The states a description names, in this order.
  private NOTED = {State::Focused, State::Checked, State::Selected, State::Pressed, State::Expanded}

  # The names of the roles by number. Programs also send names, but each
  # toolkit its own.
  private ROLES = [
    "invalid", "accelerator label", "alert", "animation", "arrow", "calendar", "canvas", "check box",
    "check menu item", "color chooser", "column header", "combo box", "date editor", "desktop icon",
    "desktop frame", "dial", "dialog", "directory pane", "drawing area", "file chooser", "filler",
    "focus traversable", "font chooser", "frame", "glass pane", "html container", "icon", "image",
    "internal frame", "label", "layered pane", "list", "list item", "menu", "menu bar", "menu item",
    "option pane", "page tab", "page tab list", "panel", "password text", "popup menu", "progress bar",
    "button", "radio button", "radio menu item", "root pane", "row header", "scroll bar", "scroll pane",
    "separator", "slider", "spin button", "split pane", "status bar", "table", "table cell",
    "table column header", "table row header", "tearoff menu item", "terminal", "text", "toggle button",
    "tool bar", "tool tip", "tree", "tree table", "unknown", "viewport", "window", "extended", "header",
    "footer", "paragraph", "ruler", "application", "autocomplete", "editbar", "embedded", "entry", "chart",
    "caption", "document frame", "heading", "page", "section", "redundant object", "form", "link",
    "input method window", "table row", "tree item", "document spreadsheet", "document presentation",
    "document text", "document web", "document email", "comment", "list box", "grouping", "image map",
    "notification", "info bar", "level bar", "title bar", "block quote", "audio", "video", "definition",
    "article", "landmark", "log", "marquee", "math", "rating", "timer", "static", "math fraction", "math root",
    "subscript", "superscript", "description list", "description term", "description value", "footnote",
    "content deletion", "content insertion", "mark", "suggestion", "push button menu", "switch",
  ]

  # The roles of what people operate.
  private INTERACTIVE = Set{
    "button", "toggle button", "check box", "radio button", "switch", "link", "text", "entry",
    "password text", "editbar", "spin button", "slider", "scroll bar", "combo box", "list item", "page tab",
    "tree item", "table cell", "table row", "table column header", "column header", "menu", "menu item",
    "check menu item", "radio menu item", "push button menu", "icon", "calendar", "color chooser", "terminal",
    "document text",
  }

  # The roles that hold text: their only action ends the input.
  private FIELDS = Set{"text", "entry", "password text", "spin button", "document text"}

  # The roles of what people read. Their names are listed; other roles
  # arrange these.
  private READABLE = Set{
    "label", "static", "heading", "paragraph", "image", "status bar", "tool tip", "alert", "notification", "caption",
    "progress bar", "level bar",
  }

  # The roles of a program's own windows, as opposed to its popups.
  private WINDOWS = Set{"frame", "dialog", "window", "alert", "file chooser", "color chooser", "font chooser"}

  private REGISTRY   = {"org.a11y.atspi.Registry", "/org/a11y/atspi/accessible/root"}
  private ACCESSIBLE = "org.a11y.atspi.Accessible"
  private COMPONENT  = "org.a11y.atspi.Component"
  private ACTION     = "org.a11y.atspi.Action"
  private TEXT       = "org.a11y.atspi.Text"
  # How many actions of a control are looked at.
  private MAX_ACTIONS = 4
  # What toolkits call the action of a click.
  private CLICKS = Set{"click", "press", "toggle", "activate", "jump"}
  # Positions relative to the window: Wayland programs know no others.
  private WINDOW_COORDS = 1_u32

  # Bounds of a walk through one window.
  private MAX_NODES = 4000
  private MAX_DEPTH =   64
  # Objects asked about at a time.
  private BATCH = 100
  # How long a program may take for all its answers to one question of the
  # agent's.
  private PATIENCE = 3.seconds
  # The most characters of a field's text that are read.
  private MAX_VALUE = 10_000
  # The most characters of a name that are kept.
  private MAX_NAME = 200

  # One object of a program's tree.
  class Node
    getter ref : Ref
    getter parent : Node?
    getter role : String
    getter name : String
    getter state : State
    # The place in the program's own coordinates, nil when it tells none.
    getter area : Harness::Rect?
    getter children : Array(Ref)

    def initialize(@ref, @parent, @role, @name, @state, @area, @children)
    end

    # Returns whether this is part of a web page.
    def in_page? : Bool
      node = self
      while node
        return true if node.role == "document web"
        node = node.parent
      end
      false
    end

    def interactive? : Bool
      INTERACTIVE.includes?(role)
    end

    def shown? : Bool
      state.showing?
    end
  end

  # What a program shows in a window. *nodes* are the objects on screen,
  # *origin* is where the window's content starts in the program's
  # coordinates. *exact* is false when its positions leave out paddings,
  # and *page_scale* is what web pages multiply theirs by.
  record Tree, view : View, window : Node, nodes : Array(Node), origin : {Int32, Int32}, exact : Bool, page_scale : Float64 do
    # Returns the place of *node* on the desktop, nil when it has none.
    def place(node : Node) : Harness::Rect?
      area = node.area || return
      scale = page_scale == 1 || !node.in_page? ? 1.0 : page_scale
      Harness::Rect.new((area.x / scale).round.to_i - origin[0] + view.area.x,
        (area.y / scale).round.to_i - origin[1] + view.area.y,
        (area.width / scale).ceil.to_i, (area.height / scale).ceil.to_i)
    end
  end

  # A control of a window; *area* is in logical pixels of the desktop.
  # *value* is the text a field holds, except for a password.
  record Control, node : Node, area : Harness::Rect, exact : Bool, value : String? = nil do
    delegate role, name, interactive?, to: node

    # Returns whether it holds text.
    def field? : Bool
      FIELDS.includes?(role)
    end

    def focused? : Bool
      node.state.focused?
    end

    def enabled? : Bool
      node.state.enabled? || node.state.sensitive?
    end

    def center : {Int32, Int32}
      {area.x + area.width // 2, area.y + area.height // 2}
    end

    def describe : String
      notes = NOTED.select { |state| node.state.includes?(state) }.map(&.to_s.downcase).to_a
      notes << "disabled" if interactive? && !enabled?
      String.build do |io|
        io << role << ' '
        name.inspect(io)
        io << (exact ? " at " : " at about ") << area.x << ',' << area.y << ' ' << area.width << 'x' << area.height
        notes.each { |note| io << ", " << note }
        value.try do |text|
          io << ", holds "
          Accessibility.cut(text).inspect(io)
        end
      end
    end
  end

  # What to tell about a window without controls.
  SILENT = "%s reports no controls; use screenshots and positions. " \
           "Chromium and Electron programs report theirs when started with --force-renderer-accessibility"

  @bus : DBus?
  # When the programs must have answered, and the call they answer.
  @deadline = Time.instant
  @reply : Reply?

  # Reads the programs on the accessibility bus at *address*; *scale*
  # returns the scale of the screen a window is on.
  def initialize(@address : String, @scale : View -> Float64)
  end

  def close : Nil
    @bus.try(&.close)
    @bus = nil
  end

  # Returns the controls and texts on screen in *view*, from top to bottom.
  # Stops once *reply* is cancelled, as all that takes one.
  def controls(view : View, reply : Reply) : Array(Control)
    found = tree(view, reply)
    read_values(list(met?(found) ? found : complete(found, reply)))
  end

  # Returns *controls* with the texts of the fields.
  private def read_values(controls : Array(Control)) : Array(Control)
    fields = controls.select { |control| control.field? && control.role != "password text" }
    texts = answers(fields.map { |control| ask(control.node.ref, TEXT, "GetText", "ii", [0, MAX_VALUE] of DBus::Value) })
    values = fields.map(&.node.ref).zip(texts).to_h
    controls.map do |control|
      body = values[control.node.ref]? || next control
      control.copy_with(value: Accessibility.string(body))
    end
  end

  # The programs that were read before, by their address on the bus.
  @met = Set(String).new

  private def met?(tree : Tree) : Bool
    !@met.add?(tree.window.ref[0])
  end

  # Reads *tree* again until it stops growing: browsers prepare a page only
  # once somebody asks for it.
  private def complete(tree : Tree, reply : Reply) : Tree
    deadline = Time.instant + 1.second
    while Time.instant < deadline
      reply.wait(100.milliseconds)
      again = tree(tree.view, reply)
      return again if again.nodes.size <= tree.nodes.size
      tree = again
    end
    tree
  end

  # Returns the control of *view* that *text* names: by its whole name, or
  # by role and name as in `button Save`. Prefers what can be operated over
  # plain text. Returns nil when there is none, also when a name merely
  # contains *text*: that may be the opposite, or the right one may still
  # be about to appear.
  def find(view : View, text : String, reply : Reply) : Control?
    wanted = Accessibility.normal(text)
    raise Failure.new("on is empty") if wanted.empty?
    named = controls(view, reply).select { |control| Accessibility.names?(control, wanted) }
    operated, read = named.partition(&.interactive?)
    found = operated.empty? ? read : operated
    return found.first? if found.size < 2
    raise Failure.new("#{text.inspect} fits several controls; name the role too, as in \"button Save\", or give x and y:\n" +
                      Accessibility.describe(found))
  end

  # Returns the controls of *view* whose role and name contain *text*, to
  # suggest them.
  def similar(view : View, text : String, reply : Reply) : Array(Control)
    wanted = Accessibility.normal(text)
    controls(view, reply).select { |control| "#{control.role} #{Accessibility.normal(control.name)}".includes?(wanted) }
  end

  # Returns whether *wanted* is the name of *control*, or its role and name;
  # the role alone for one without a name.
  def self.names?(control : Control, wanted : String) : Bool
    name = normal(control.name)
    return wanted == control.role if name.empty?
    wanted == name || wanted == "#{control.role} #{name}"
  end

  # Describes some of *controls* for an error message.
  def self.describe(controls : Array(Control)) : String
    controls.first(20).join('\n', &.describe)
  end

  # Returns *text* without what differs between a label and how people cite
  # it: case, spacing, the dots of "Open…" and the quotes of a description.
  def self.normal(text : String) : String
    text.sub(/\A([a-z ]*)"(.*)"\z/m, "\\1\\2").downcase.split.join(' ').rchop("…").rchop("...").rstrip
  end

  # Returns the desktop position to point at for *control* of *view*.
  def point(view : View, control : Control) : {Int32, Int32}
    unless control.exact
      raise Failure.new("GTK 4 does not tell the exact place of #{control.describe}; a plain click on a button works with on, " \
                        "for the rest use a screenshot and x and y")
    end
    x, y = control.center
    unless view.area.includes?(x, y) || popup?(control.node)
      raise Failure.new("#{control.describe} is outside the visible part of the window; scroll to it first")
    end
    {x, y}
  end

  # Asks the program to do what a click on *control* does; for one whose
  # place it does not tell. Raises when it offers no such action.
  def press(control : Control, reply : Reply) : Nil
    limit(reply)
    ref = control.node.ref
    unless FIELDS.includes?(control.role)
      # GetActions would tell all at once, but with translated names
      names = answers((0...MAX_ACTIONS).map { |i| ask(ref, ACTION, "GetName", "i", [i] of DBus::Value) })
      index = names.index { |name| CLICKS.includes?(Accessibility.string(name).downcase) }
      done = index && answers([ask(ref, ACTION, "DoAction", "i", [index] of DBus::Value)]).first
      return if done
    end
    raise Failure.new("GTK 4 neither tells the exact place of #{control.describe} nor offers to click it; " \
                      "move the focus there with Tab, or use a screenshot and x and y")
  end

  # The roles whose content can reach outside the window.
  private POPUPS = Set{"popup menu", "menu", "combo box"}

  private def popup?(node : Node) : Bool
    while node
      return true if POPUPS.includes?(node.role)
      node = node.parent
    end
    false
  end

  private def list(tree : Tree) : Array(Control)
    named = tree.nodes.select { |node| node.interactive? || (READABLE.includes?(node.role) && !node.name.blank?) }
    dropped = Set(UInt64).new
    # a button and its label, or a button around a button, are one control
    named.each do |node|
      above = node.parent
      while above
        if above.interactive? && (node.name.blank? || above.name == node.name)
          dropped << (node.interactive? && !node.name.blank? ? above : node).object_id
        end
        above = above.parent
      end
    end
    controls = named.compact_map do |node|
      next if dropped.includes?(node.object_id)
      tree.place(node).try { |area| Control.new(node, area, tree.exact) }
    end
    controls.sort_by! { |control| {control.area.y, control.area.x} }
  end

  # Reads what the program of *view* shows in that window.
  private def tree(view : View, reply : Reply) : Tree
    limit(reply)
    app, window, popups = locate(view)
    nodes = [window] + popups
    level = nodes
    MAX_DEPTH.times do
      below = level.flat_map { |node| node.children.map { |ref| {ref, node.as(Node?)} } }
      break if below.empty? || nodes.size >= MAX_NODES
      level = read(below.first(MAX_NODES - nodes.size)).select(&.shown?)
      nodes += level
    end
    area = window.area || view.area
    # programs count from the edge of their shadow, which is around the window
    origin = {area.x + (area.width - view.area.width) // 2, area.y + (area.height - view.area.height) // 2}
    toolkit, version = toolkit(app)
    # GTK 4 leaves out the paddings and borders of containers, and Chromium
    # gives what is in a page in pixels of the screen
    Tree.new(view, window, nodes, origin, !(toolkit == "GTK" && version.starts_with?("4.")),
      toolkit == "Chromium" ? @scale.call(view) : 1.0)
  end

  # Returns the program of *view*, its object for the window, and those of
  # the popups open beside it.
  private def locate(view : View) : {Ref, Node, Array(Node)}
    apps = Accessibility.refs(answers([ask(REGISTRY, ACCESSIBLE, "GetChildren")]).first)
    pids = answers(apps.map { |(sender, _)| bus.send_call(*DBus::BUS, "GetConnectionUnixProcessID", "s", [sender] of DBus::Value) })
    own = apps.zip(pids).compact_map { |app, body| app if body.try(&.first?).as?(UInt32) == view.pid }
    tops = own.flat_map do |app|
      children = answers([ask(app, ACCESSIBLE, "GetChildren")]).first
      read(Accessibility.refs(children).map { |ref| {ref, nil.as(Node?)} })
    end
    windows, others = tops.partition { |node| WINDOWS.includes?(node.role) }
    window = Accessibility.choose(windows, view) ||
             raise Failure.new(SILENT % view.title.inspect)
    app = own.find! { |(sender, _)| sender == window.ref[0] }
    {app, window, others.select(&.shown?)}
  end

  # Returns the one of *windows* that is *view*.
  def self.choose(windows : Array(Node), view : View) : Node?
    return windows.first? if windows.size < 2
    {->(node : Node) { node.name == view.title },
     ->(node : Node) { node.area.try { |area| area.width == view.area.width && area.height == view.area.height } || false },
     ->(node : Node) { node.state.active? == view.focused }}.each do |same|
      found = windows.select(&same)
      return found.first if found.size == 1
      windows = found unless found.empty?
    end
    raise Failure.new("the program has several windows like #{view.title.inspect}; use a screenshot and positions")
  end

  # Returns the name and version of the toolkit of *app*.
  private def toolkit(app : Ref) : {String, String}
    name, version = answers({"ToolkitName", "Version"}.map { |key| property(app, "org.a11y.atspi.Application", key) }.to_a)
    {Accessibility.string(name), Accessibility.string(version)}
  end

  # Reads the objects *refs*, each with its parent; leaves out those that
  # are gone.
  private def read(refs : Array({Ref, Node?})) : Array(Node)
    nodes = [] of Node
    refs.each_slice(BATCH) do |slice|
      # everything is asked before the first answer is awaited, so a batch
      # takes about as long as one question
      serials = slice.flat_map do |(ref, _)|
        [ask(ref, ACCESSIBLE, "GetRole"), property(ref, ACCESSIBLE, "Name"), ask(ref, ACCESSIBLE, "GetState"),
         ask(ref, COMPONENT, "GetExtents", "u", [WINDOW_COORDS] of DBus::Value), ask(ref, ACCESSIBLE, "GetChildren")]
      end
      answers(serials).each_slice(5).zip(slice.each) do |(role, name, state, extents, children), (ref, parent)|
        next unless role && state
        nodes << Node.new(ref, parent, Accessibility.role(role), Accessibility.name(name), Accessibility.state(state),
          Accessibility.area(extents), Accessibility.refs(children))
      end
    end
    nodes
  end

  protected def self.role(body : Array(DBus::Value)) : String
    body.first?.as?(UInt32).try { |number| ROLES[number]? } || "unknown"
  end

  # Returns the name in *body*, cut to a length an agent can do with.
  protected def self.name(body : Array(DBus::Value)?) : String
    cut(string(body))
  end

  def self.cut(text : String) : String
    text.size > MAX_NAME ? "#{text[0, MAX_NAME - 1]}…" : text
  end

  protected def self.string(body : Array(DBus::Value)?) : String
    value = body.try(&.first?)
    value = value.value if value.is_a?(DBus::Variant)
    value.as?(String) || ""
  end

  protected def self.state(body : Array(DBus::Value)) : State
    words = body.first?.as?(Array(DBus::Value)) || [] of DBus::Value
    low = words[0]?.as?(UInt32) || 0_u32
    # the other word holds nothing used here
    State.new(low.to_u64) & State::All
  end

  protected def self.area(body : Array(DBus::Value)?) : Harness::Rect?
    values = body.try(&.first?).as?(Array(DBus::Value)) || return
    x, y, width, height = values.compact_map(&.as?(Int32)).in_groups_of(4, 0).first? || return
    Harness::Rect.new(x, y, width, height) if width > 0 && height > 0
  end

  protected def self.refs(body : Array(DBus::Value)?) : Array(Ref)
    (body.try(&.first?).as?(Array(DBus::Value)) || [] of DBus::Value).compact_map { |value| ref(value) }
  end

  protected def self.ref(value : DBus::Value?) : Ref?
    pair = value.as?(Array(DBus::Value)) || return
    sender, path = pair[0]?.as?(String), pair[1]?.as?(String)
    {sender, path} if sender && path && !path.ends_with?("/null")
  end

  private def ask(ref : Ref, interface : String, member : String, signature : String = "",
                  args : Array(DBus::Value) = [] of DBus::Value) : UInt32
    bus.send_call(ref[0], ref[1], interface, member, signature, args)
  end

  private def property(ref : Ref, interface : String, name : String) : UInt32
    ask(ref, "org.freedesktop.DBus.Properties", "Get", "ss", [interface, name] of DBus::Value)
  end

  # Starts the time for the answers to come.
  private def limit(@reply : Reply) : Nil
    @deadline = Time.instant + PATIENCE
  end

  # Returns the answers to the calls *serials*, nil for a refused one.
  private def answers(serials : Array(UInt32)) : Array(Array(DBus::Value)?)
    @reply.try(&.wait(Time::Span.zero))
    serials.map do |serial|
      bus.wait(serial, @deadline - Time.instant).body.as(Array(DBus::Value)?)
    rescue DBus::Refused
      nil
    end
  rescue DBus::NoReply
    # the answers still to come are of no use
    close
    raise Failure.new("the program did not tell its controls within #{PATIENCE.total_seconds.to_i} s; it may be busy")
  rescue ex : DBus::Error | IO::Error
    close
    raise Failure.new("the accessibility bus is gone: #{ex.message}")
  end

  private def bus : DBus
    @bus ||= begin
      DBus.connect(@address)
    rescue ex : DBus::Error
      raise Failure.new("no accessibility bus: #{ex.message}")
    end
  end
end
