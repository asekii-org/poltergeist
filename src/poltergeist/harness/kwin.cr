require "json"
require "file_utils"
require "./dbus"
require "./image"

# :nodoc:
# Drives KWin through its D-Bus scripting interface.
#
# KWin scripts cannot be called, only call. One script therefore stays
# loaded and asks for work: the reply to its call is JavaScript to run, and
# its next call brings the result and asks again.
class Poltergeist::Harness::KWin
  class Error < Exception
  end

  # A window as KWin reports it; *frame* includes decorations, *client* not,
  # *buffer* is its surface including client-side shadows.
  record Window, id : String, caption : String, pid : Int64, frame : Rect, client : Rect, buffer : Rect,
    active : Bool, state : String, attention : Bool = false, app_id : String = ""

  private SERVICE   = "org.kde.KWin"
  private INTERFACE = "org.poltergeist.Harness"

  # How long a request for work may wait for its reply. KWin drops the
  # reply after 25 s, D-Bus' usual timeout.
  private PATIENCE = 20.seconds

  getter bus : DBus

  @token = 0
  @dir : String
  @name : String
  # The plugin name of the `#watch` script, nil before it runs.
  @watch : String? = nil
  # The resource class of the active window as `#watch` last reported it.
  @active = ""
  # The internal id of that window.
  @active_id = ""
  # The plugin name of the script that asks for work, nil before it runs.
  @worker : String? = nil
  # Its request that has no reply yet, and when that came.
  @request : {DBus::Message, Time::Instant}?
  @on_signal : Proc(DBus::Message, Nil)?

  def initialize(@bus : DBus, @timeout : Time::Span = 5.seconds)
    @name = "org.poltergeist.p#{Process.pid}"
    @bus.request_name(@name)
    @dir = File.join(Dir.tempdir, "poltergeist-#{Process.pid}")
    Dir.mkdir_p(@dir)
  end

  # Passes the signals that arrive on the bus to the block.
  def on_signal(&block : DBus::Message ->) : Nil
    @on_signal = block
  end

  def cleanup : Nil
    {@watch, @worker}.each { |plugin| unload(plugin) if plugin }
    @watch = @worker = @request = nil
    FileUtils.rm_rf(@dir)
  end

  # Starts a script that reports every window activation, so that
  # `#active_class` follows the active window without a request.
  def watch : Nil
    return if @watch
    plugin = "poltergeist-#{Process.pid}-watch"
    load(plugin, <<-JS)
      (function () {
        function report() {
          var w = workspace.activeWindow;
          callDBus(#{@name.to_json}, "/", #{INTERFACE.to_json}, "activated", w ? String(w.resourceClass) : "", w ? String(w.internalId) : "");
        }
        workspace.windowActivated.connect(report);
        report();
      })();
      JS
    @watch = plugin
  end

  # Runs *source* inside KWin under the name *plugin*.
  private def load(plugin : String, source : String) : Nil
    path = File.join(@dir, "#{plugin}.js")
    File.write(path, source)
    begin
      @bus.call(SERVICE, "/Scripting", "org.kde.kwin.Scripting", "loadScript", "ss", [path, plugin] of DBus::Value)
      @bus.call(SERVICE, "/Scripting", "org.kde.kwin.Scripting", "start")
    ensure
      File.delete?(path)
    end
  end

  # Returns the resource class of the active window ("" for none), from
  # the reports of `#watch` that have arrived; never blocks.
  def active_class : String
    drain
    @active
  end

  # Returns the internal id of the active window ("" for none), from the
  # reports of `#watch` that have arrived; never blocks.
  def active_id : String
    drain
    @active_id
  end

  private def drain : Nil
    @bus.poll
    while message = @bus.next?
      dispatch(message, 0)
    end
  end

  # Runs *body*, a JavaScript function body, inside KWin and returns what it
  # returns. `find(cls)` returns the newest window with that resource class
  # or null, `get(id)` the window with that internal id or throws, `info(w)`
  # describes a window.
  def eval(body : String) : JSON::Any
    request = pending_request || start_worker
    @request = nil
    token = @token += 1
    @bus.reply(request, "ss", [token.to_s, body] of DBus::Value)
    result = await(token)
    if error = result["error"]?.try(&.as_s?)
      raise Error.new("KWin script: #{error}")
    end
    result["value"]
  end

  # Returns the worker's request for work while KWin still takes a reply.
  private def pending_request : DBus::Message?
    message, came = @request || return
    message if came.elapsed < PATIENCE
  end

  # Loads the worker, in place of one that no longer listens, and returns
  # its first request.
  private def start_worker : DBus::Message
    @worker.try { |plugin| unload(plugin) }
    token = @token += 1
    plugin = "poltergeist-#{Process.pid}-#{token}"
    @worker = plugin
    load(plugin, worker(token))
    await(token)
    pending_request || raise Error.new("KWin script did not ask for work")
  end

  private def await(token : Int32) : JSON::Any
    deadline = Time.instant + @timeout
    loop do
      raise Error.new("KWin script did not answer") if Time.instant >= deadline
      message = begin
        @bus.next
      rescue IO::TimeoutError
        raise Error.new("KWin script did not answer")
      end
      dispatch(message, token).try { |result| return result }
    end
  end

  # Takes *message*: records a `#watch` report, or keeps the worker's
  # request and returns the result it brings when that is numbered *token*.
  private def dispatch(message : DBus::Message, token : Int32) : JSON::Any?
    if message.kind.signal?
      @on_signal.try(&.call(message))
      return
    end
    return unless message.kind.method_call?
    args = message.body
    if message.interface == INTERFACE && message.member == "result"
      # an answer nobody waits for any more comes from a worker given up on
      return unless args.size == 2 && args[0] == token.to_s
      @request = {message, Time.instant}
      return JSON.parse(args[1].as(String))
    end
    @bus.reply(message)
    if message.interface == INTERFACE && message.member == "activated"
      @active = args.first?.as?(String) || ""
      @active_id = args[1]?.as?(String) || ""
    end
    nil
  end

  private def unload(plugin : String) : Nil
    @bus.call(SERVICE, "/Scripting", "org.kde.kwin.Scripting", "unloadScript", "s", [plugin] of DBus::Value)
  rescue DBus::Error
  end

  # Returns the source of the worker, whose first request is numbered *token*.
  private def worker(token : Int32) : String
    <<-JS
      (function () {
        function rect(r) { return {x: Math.round(r.x), y: Math.round(r.y), width: Math.round(r.width), height: Math.round(r.height)}; }
        function find(cls) {
          var list = workspace.windowList(), found = null;
          for (var i = 0; i < list.length; i++) if (list[i].resourceClass == cls) found = list[i];
          return found;
        }
        function get(id) {
          var list = workspace.windowList();
          for (var i = 0; i < list.length; i++) if (String(list[i].internalId) == id) return list[i];
          throw "the window is gone";
        }
        function info(w) {
          return {id: String(w.internalId), caption: String(w.caption), pid: w.pid,
                  frame: rect(w.frameGeometry), client: rect(w.clientGeometry), buffer: rect(w.bufferGeometry),
                  active: w.active, attention: w.demandsAttention, app_id: String(w.resourceClass),
                  state: w.minimized ? "minimized" : w.fullScreen ? "fullscreen" :
                         w.maximizeMode == 3 ? "maximized" : "normal"};
        }
        function answer(token, out) {
          callDBus(#{@name.to_json}, "/", #{INTERFACE.to_json}, "result", token, JSON.stringify(out), work);
        }
        function work(token, body) {
          var out;
          try { var v = eval("(function () {" + body + "\\n})()"); out = {value: v === undefined ? null : v}; }
          catch (e) { out = {error: String(e)}; }
          answer(token, out);
        }
        answer(#{token.to_s.to_json}, {value: null});
      })();
      JS
  end

  # Returns the newest window whose resource class (Wayland app id) is
  # *cls*: after a pane is torn off, the torn-off one.
  def window(cls : String) : Window?
    v = eval("var w = find(#{cls.to_json}); return w ? info(w) : null;")
    v.raw.nil? ? nil : parse_window(v)
  end

  # Returns the programs' windows, bottom first, without panels, the
  # desktop and popups.
  def windows : Array(Window)
    v = eval(<<-JS)
      return workspace.stackingOrder.filter(function (w) {
        return !w.deleted && (w.normalWindow || w.dialog || w.utility);
      }).map(info);
      JS
    v.as_a.map { |window| parse_window(window) }
  end

  # Runs *body* with `w` set to the window with internal id *id*.
  def on_window(id : String, body : String) : JSON::Any
    eval("var w = get(#{id.to_json}); #{body}")
  end

  # Returns the window that covers the one with internal id *id* at *x*,
  # *y*; nil when that one, a dialog or a popup of it is on top there.
  # Displays that pass input on, such as the volume's, do not count.
  def cover(id : String, x : Int32, y : Int32) : Window?
    v = eval(<<-JS)
      var list = workspace.windowAt({x: #{x}, y: #{y}}, -1);
      for (var i = 0; i < list.length; i++) {
        if (list[i].deleted || list[i].minimized || list[i].onScreenDisplay) continue;
        for (var w = list[i]; w; w = w.transientFor) if (String(w.internalId) == #{id.to_json}) return null;
        return info(list[i]);
      }
      return null;
      JS
    v.raw.nil? ? nil : parse_window(v)
  end

  # Returns the scale of the screen the window with internal id *id* is on.
  def scale(id : String) : Float64
    v = on_window(id, "return w.output.devicePixelRatio;")
    v.as_f? || v.as_i.to_f
  end

  # Returns whether the window with internal id *id* is the one with id
  # *ancestor* or transient for it, directly or through others.
  def within?(id : String, ancestor : String) : Bool
    on_window(id, "while (w && String(w.internalId) != #{ancestor.to_json}) w = w.transientFor; return !!w;").as_bool
  end

  # Returns the windows transient for the window with internal id *id*,
  # directly or through others (popup menus and their submenus), parents
  # before their children.
  def popups(id : String) : Array(Window)
    v = eval(<<-JS)
      var list = workspace.windowList(), out = [];
      for (var i = 0; i < list.length; i++) {
        var depth = 0, p = list[i].transientFor;
        while (p && String(p.internalId) != #{id.to_json}) { p = p.transientFor; depth++; }
        if (p) out.push({depth: depth, window: info(list[i])});
      }
      out.sort(function (a, b) { return a.depth - b.depth; });
      return out.map(function (e) { return e.window; });
      JS
    v.as_a.map { |window| parse_window(window) }
  end

  # Polls for the window of *cls* until *timeout*.
  def wait_window(cls : String, timeout : Time::Span) : Window
    deadline = Time.instant + timeout
    loop do
      if w = window(cls)
        return w
      end
      raise Error.new("no window with app id #{cls} after #{timeout.total_seconds}s") if Time.instant >= deadline
      sleep 100.milliseconds
    end
  end

  # Activates the window, drops its server-side decoration, keeps it above
  # others and moves its client area to *x*, *y*.
  #
  # Without a decoration KWin draws the client area whole: Breeze rounds
  # the bottom corners of decorated windows, which shots would show.
  def place(cls : String, x : Int32, y : Int32) : Window
    parse_window(eval(<<-JS))
      var w = find(#{cls.to_json});
      if (!w) throw "no window " + #{cls.to_json};
      w.minimized = false;
      w.noBorder = true;
      w.keepAbove = true;
      var f = w.frameGeometry, c = w.clientGeometry;
      w.frameGeometry = {x: #{x} - (c.x - f.x), y: #{y} - (c.y - f.y), width: f.width, height: f.height};
      workspace.activeWindow = w;
      return info(w);
      JS
  end

  # Activates the window.
  def activate(cls : String) : Nil
    eval(<<-JS)
      var w = find(#{cls.to_json});
      if (!w) throw "no window " + #{cls.to_json};
      workspace.activeWindow = w;
      JS
  end

  # Activates the desktop's own window, so no other window has the focus.
  def activate_desktop : Nil
    eval(<<-JS)
      var d = workspace.windowList().find(function (w) { return w.desktopWindow; });
      if (!d) throw "no desktop window";
      workspace.activeWindow = d;
      JS
  end

  # Resizes the client area to *width* by *height* pixels.
  def resize(cls : String, width : Int32, height : Int32) : Window
    parse_window(eval(<<-JS))
      var w = find(#{cls.to_json});
      if (!w) throw "no window " + #{cls.to_json};
      var f = w.frameGeometry, c = w.clientGeometry;
      w.frameGeometry = {x: f.x, y: f.y, width: #{width} + (f.width - c.width), height: #{height} + (f.height - c.height)};
      return info(w);
      JS
  end

  # Asks the window to close.
  def close(cls : String) : Nil
    eval("var w = find(#{cls.to_json}); if (w) w.closeWindow();")
  end

  # Returns the active window, nil for none.
  def active_window : Window?
    v = eval("var w = workspace.activeWindow; return w ? info(w) : null;")
    v.raw.nil? ? nil : parse_window(v)
  end

  # Returns the pointer position in global logical coordinates.
  def cursor : {Int32, Int32}
    v = eval("var p = workspace.cursorPos; return [p.x, p.y];")
    {number(v[0]), number(v[1])}
  end

  # Returns the room panels and docks keep windows off on the active
  # screen: `{top, right, bottom, left}` logical pixels.
  def reserved : {Int32, Int32, Int32, Int32}
    v = eval(<<-JS)
      var s = workspace.activeScreen, g = s.geometry;
      var a = workspace.clientArea(KWin.MaximizeArea, s, workspace.currentDesktop);
      return [a.y - g.y, g.x + g.width - a.x - a.width, g.y + g.height - a.y - a.height, a.x - g.x];
      JS
    {number(v[0]), number(v[1]), number(v[2]), number(v[3])}
  end

  # Returns the bounding box of all outputs in logical coordinates.
  def desktop : Rect
    parse_rect(eval("return rect(workspace.virtualScreenGeometry);"))
  end

  private def parse_window(v : JSON::Any) : Window
    Window.new(v["id"].as_s, v["caption"].as_s, number(v["pid"]).to_i64,
      parse_rect(v["frame"]), parse_rect(v["client"]), parse_rect(v["buffer"]), v["active"].as_bool,
      v["state"]?.try(&.as_s?) || "normal", v["attention"]?.try(&.as_bool?) || false, v["app_id"]?.try(&.as_s?) || "")
  end

  private def parse_rect(v : JSON::Any) : Rect
    Rect.new(number(v["x"]), number(v["y"]), number(v["width"]), number(v["height"]))
  end

  private def number(v : JSON::Any) : Int32
    v.as_i? || v.as_f.round.to_i32
  end
end
