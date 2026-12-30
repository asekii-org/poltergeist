require "./macro"
require "./sessions"

# :nodoc:
# Turns what an agent does to a session into the steps of a macro.
#
# What holds for this run only is replaced: window ids by names, process ids
# by the number of the launch, positions by the control there.
class Poltergeist::MCP::Recorder
  alias Arguments = Macro::Arguments

  # The tools whose calls are steps; `input` hands in its own.
  TOOLS = Set{"launch", "window", "configure", "drop", "clipboard_write", "wait", "program_stop"}

  # Controls where it matters which part is clicked.
  private PLACES = Set{"slider", "scroll bar", "calendar", "color chooser", "terminal", "document text", "table", "canvas"}
  # A text field higher than this has lines to click between.
  private LINE_HEIGHT = 80

  getter steps = [] of Macro::Step
  # The names of values that are not written down.
  getter secrets = [] of String

  # How windows were called, by id, as one that closed has no name any more.
  @names = {} of String => String
  # The id and app id of the window that had the focus at the last input.
  @focus = {"", ""}
  @passwords = [] of String
  # How many programs ran before.
  @launched : Int32

  # Records *session* from now on; *locate* returns the desktop position of
  # a pixel of a screenshot.
  def initialize(@session : Session, @locate : Proc(Int32, Float64, Float64, {Int32, Int32}))
    @launched = @session.programs.size
    @session.desktop.windows.each { |view| name(view) }
  end

  # Returns the step a call of tool *tool* is; call this before the tool runs.
  def prepare(tool : String, args : Arguments) : Macro::Step
    @session.desktop.windows.each { |view| name(view) }
    args = args.reject("session", "show")
    {"window", "gone", "focused"}.each do |key|
      args[key]?.try(&.as_s?).try { |given| args[key] = JSON::Any.new(@names[given]? || given) }
    end
    if pid = args.delete("pid").try(&.as_i?)
      index = @session.programs.index { |program| program.pid == pid }
      args["program"] = JSON::Any.new((index - @launched + 1).to_i64) if index && index >= @launched
    end
    # a drop onto a picture
    if (shot = args.delete("shot").try(&.as_i?)) && (x = args["x"]?) && (y = args["y"]?)
      put(args, "", *@locate.call(shot, number(x), number(y)))
    end
    Macro::Step.new(tool, args)
  end

  private def number(any : JSON::Any) : Float64
    any.as_f? || any.as_i64.to_f
  end

  def add(step : Macro::Step) : Nil
    @steps << step
  end

  # Notes the window that *steps* are about to go to; *window* is the one
  # the call names.
  def start_input(window : View?) : Nil
    view = window || @session.desktop.windows.find(&.focused) || return
    id, program = @focus
    return if view.id == id
    focus = name(view) || return
    # the program had time to open or close a window: a replay has to wait,
    # and not take the old window for the new one
    focus = view.title if view.app_id == program && !view.title.blank?
    @steps << Macro::Step.new("wait", {"focused" => JSON::Any.new(focus)}) unless window
    @focus = {view.id, view.app_id}
  end

  # Returns the input step *args*; *place* is its position on the desktop.
  # Call this before the step runs, as what is clicked may go away.
  def input_step(args : Arguments, window : View?, reply : Reply, & : String, String -> {Int32, Int32}) : Arguments
    args = args.dup
    if args.has_key?("x") && args.has_key?("y")
      x, y = yield "x", "y"
      if !args.has_key?("to_x") && (control = control_at(window, x, y, reply))
        args = args.reject("x", "y").merge({"on" => JSON::Any.new(control)})
      else
        put(args, "", x, y)
      end
    end
    if args.has_key?("to_x") && args.has_key?("to_y")
      x, y = yield "to_x", "to_y"
      put(args, "to_", x, y)
    end
    if args["action"].as_s.in?("type", "commit") && (text = args["text"]?.try(&.as_s?)) && in_password?(window, reply)
      args["text"] = JSON::Any.new("{{#{secret(text)}}}")
    end
    args
  end

  # Adds the *done* steps of one call of `input`.
  def add_input(done : Array(Arguments), window : View?) : Nil
    return if done.empty?
    named = window.try { |view| name(view) }
    if done.size == 1
      args = done.first
      name = args["action"].as_s
      args = args.reject("action")
      args["window"] = JSON::Any.new(named) if named
      return add(Macro::Step.new(name, args))
    end
    args = Arguments.new
    args["window"] = JSON::Any.new(named) if named
    args["steps"] = JSON::Any.new(done.map { |each| JSON::Any.new(each) })
    add(Macro::Step.new("input", args))
  end

  # Returns the macro of the steps so far, without those numbered in *drop*.
  # *values* are texts to replace by a name.
  def to_macro(name : String, description : String, values : Hash(String, String), drop : Array(Int32)) : Macro
    kept = @steps.each_with_index(1).reject { |(_, number)| drop.includes?(number) }.map(&.first).to_a
    raise Failure.new("nothing was recorded") if kept.empty?
    # a longer text may hold a shorter one
    values.to_a.sort_by { |(_, text)| -text.size }.each do |(key, text)|
      raise Failure.new("the value of #{key} is empty") if text.empty?
      found = false
      kept = kept.map do |step|
        Macro::Step.new(step.name, Macro.replace(step.args) do |given|
          found ||= given.includes?(text)
          given.gsub(text, "{{#{key}}}")
        end)
      end
      raise Failure.new("no step holds #{text.inspect}, the value of #{key}") unless found
    end
    used = kept.map(&.args.to_json).join
    all = {} of String => String?
    values.each { |key, text| all[key] = text }
    secrets.each { |key| all[key] = nil if used.includes?("{{#{key}}}") }
    Macro.new(name, description, @session.desktop.settings, all, kept)
  end

  private def put(args : Arguments, prefix : String, x : Int32, y : Int32) : Nil
    args["#{prefix}x"] = JSON::Any.new(x.to_i64)
    args["#{prefix}y"] = JSON::Any.new(y.to_i64)
  end

  # Returns the shortest text that names only *view*, nil when none does.
  private def name(view : View) : String?
    found = {view.app_id, view.title}.find do |text|
      !text.blank? && (named = @session.fitting(text)).size == 1 && named.first.id == view.id
    end
    @names[view.id] = found if found
    @names[view.id]?
  end

  # Returns how `on` names the control at *x*, *y*; nil where only the
  # position tells.
  private def control_at(window : View?, x : Int32, y : Int32, reply : Reply) : String?
    view = @session.window_or_focused(window.try(&.id))
    reader = @session.desktop.accessibility
    control = reader.controls(view, reply).select { |each| each.exact && each.interactive? && each.area.includes?(x, y) }
      .min_by? { |each| each.area.width.to_i64 * each.area.height } || return
    return if PLACES.includes?(control.role) || (control.field? && control.area.height > LINE_HEIGHT)
    text = "#{control.role} #{control.name}".strip
    text if reader.find(view, text, reply).try(&.node.ref) == control.node.ref
  rescue ex : Failure
    raise ex if reply.cancelled?
    nil
  end

  private def in_password?(window : View?, reply : Reply) : Bool
    view = @session.window_or_focused(window.try(&.id))
    @session.desktop.accessibility.controls(view, reply).any? { |each| each.role == "password text" && each.focused? }
  rescue ex : Failure
    raise ex if reply.cancelled?
    false
  end

  # Returns the name of the value that stands for the password *text*.
  private def secret(text : String) : String
    index = @passwords.index(text) || begin
      @passwords << text
      secrets << (secrets.empty? ? "password" : "password#{secrets.size + 1}")
      @passwords.size - 1
    end
    secrets[index]
  end
end
