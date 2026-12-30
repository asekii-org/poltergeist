require "io/console"
require "./server"

# :nodoc:
# Replays macros from the command line. Exits with 0 when every step was
# done, 1 when one failed and 2 for wrong arguments.
class Poltergeist::MCP::Replay
  # Wrong arguments.
  private class Usage < Exception
  end

  @given : String?
  @values = {} of String => String
  @visible = false
  @live = false
  @sure = false
  @shot : String?

  # Runs the command line *args*, whose first word is `macros` or `replay`;
  # returns the exit status.
  def self.run(args : Array(String)) : Int32
    return list if args.first == "macros"
    new(args[1..]).run
  rescue ex : Usage
    STDERR.puts "poltergeist-mcp replay: #{ex.message}"
    2
  rescue ex : Failure | Error
    STDERR.puts ex.message
    1
  end

  private def self.list : Int32
    reply = Reply.new
    Tools.find("macros").call(Sessions.new(->(_id : String) { "" }), Args.new(Macro::Arguments.new), reply)
    puts reply
    0
  end

  def initialize(args : Array(String))
    rest = args.dup
    while arg = rest.shift?
      case arg
      when "-v", "--value"
        name, equals, value = (rest.shift? || raise Usage.new("#{arg} wants NAME=VALUE")).partition('=')
        raise Usage.new("#{arg} wants NAME=VALUE") if equals.empty?
        @values[name] = value
      when "--shot"    then @shot = rest.shift? || raise Usage.new("--shot wants a path")
      when "--visible" then @visible = true
      when "--live"    then @live = true
      when "--yes"     then @sure = true
      else
        raise Usage.new("unknown option #{arg}") if arg.starts_with?('-')
        raise Usage.new("one macro at a time") if @given
        @given = arg
      end
    end
  end

  def run : Int32
    found = Macro.find(@given || raise Usage.new("name a macro; `poltergeist-mcp macros` lists them"))
    values = found.fill(@values) { |key| ask(key) }
    allow_live(found) if found.live?
    sessions = Sessions.new(->(_id : String) { "" })
    {Signal::INT, Signal::TERM, Signal::HUP}.each { |signal| signal.trap { exit 130 if sessions.abandon } }
    Reaper.sweep
    begin
      replay(sessions, found, values)
    ensure
      sessions.abandon
    end
  end

  private def replay(sessions : Sessions, found : Macro, values : Hash(String, String)) : Int32
    reply = Reply.new
    session = Tools::Player.open(sessions, found, reply, @visible)
    start = Time.instant
    begin
      Tools::Player.new(sessions, session, found, values, reply).run { |number, text| puts "#{number}/#{found.steps.size} #{text}" }
    rescue ex : Failure
      shoot(session)
      STDERR.puts ex.message
      return 1
    end
    shoot(session)
    puts "#{found.name}: did all #{found.steps.size} steps in #{start.elapsed.total_seconds.round(1)} s"
    0
  end

  private def shoot(session : Session) : Nil
    path = @shot || return
    desktop = session.desktop
    desktop.shot(desktop.area).write(File.expand_path(path))
  rescue ex : Failure | Error | File::Error
    STDERR.puts "no screenshot: #{ex.message}"
  end

  # Asks the person at the terminal for the value *key*, without showing it.
  private def ask(key : String) : String?
    return unless STDIN.tty? && STDERR.tty?
    STDERR.print "#{key}: "
    value = STDIN.noecho(&.gets)
    STDERR.puts
    value.presence
  end

  # Raises unless the user wants *found* to take over their own desktop.
  private def allow_live(found : Macro) : Nil
    raise Usage.new("#{found.name} controls your own desktop; pass --live to let it") unless @live
    return if @sure
    raise Usage.new("nobody can be asked here; pass --yes as well") unless STDIN.tty? && STDERR.tty?
    STDERR.print "Let #{found.name} take over your keyboard and pointer? Escape stops it. [y/N] "
    raise Failure.new("not replayed") unless STDIN.gets.try(&.strip.downcase).in?("y", "yes")
  end
end
