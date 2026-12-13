require "file_utils"
require "./app"
require "./case"
require "./subject"
require "./input"
require "./judge"
require "./backends/kde"
require "./backends/sway"

# :nodoc:
# Runs cases on a backend: launches the app per case, places its window,
# replays the steps and compares screenshots with the goldens.
class Poltergeist::Harness::Runner
  class Failure < Exception
  end

  record Result, test : Case, passed : Bool, message : String?, elapsed : Time::Span

  # Options of a run.
  record Options, binary : String, out_dir : String, update : Bool, fail_fast : Bool, verbose : Bool,
    mode : String = "kde"

  # Errors of the steps that fail the case instead of the run.
  private alias StepError = Backend::Error | KWin::Error | Input::Error | Screenshot::Error | Image::Error |
                            DBus::Error | Keymap::Error | App::Error | Judge::Error

  @input : Input
  @app : App? = nil
  # What docks kept off the screen's edges when the case opened, for `reserved`.
  @reserved : {Int32, Int32, Int32, Int32}? = nil
  # Set by `free-focus`: typing leaves the focus where the desktop put it.
  @free_focus = false
  @count = 0

  def initialize(@options : Options, @backend : Backend, @subject : Subject)
    @input = Input.new(@backend)
    {Signal::INT, Signal::TERM, Signal::HUP}.each do |sig|
      sig.trap { abort_run("interrupted by #{sig}") }
    end
  end

  # Closes the backend.
  def close : Nil
    @backend.close
  end

  private STOPPED = "aborted by Escape"

  # Aborts the run when the user stopped it.
  private def check_stop : Nil
    abort_run(STOPPED) if @backend.stopped?
  end

  private def abort_run(why : String) : Nil
    @input.release_all rescue nil
    @app.try { |a| a.stop rescue nil }
    @backend.close rescue nil
    STDERR.puts "\n#{why}"
    exit 130
  end

  # Runs *test* and returns its result.
  def run(test : Case) : Result
    started = Time.instant
    dir = File.expand_path(File.join(@options.out_dir, test.name))
    @subject.cleanup(dir)
    FileUtils.rm_rf(dir)
    Dir.mkdir_p(dir)
    @count += 1
    app_id = "poltergeist-#{Process.pid}-#{@count}"
    deadline = Time.instant + test.timeout
    app = nil
    begin
      @backend.layout(test.layout, test.variant)
      program, args = @backend.command(@options.binary, @subject.arguments(test, app_id))
      env = @backend.env(app_id, dir).merge(@subject.env(test, dir))
      @reserved = test.steps.any?(Case::Steps::Reserved) ? @backend.reserved : nil
      app = App.new(program, args, env, app_id, dir, File.join(dir, "#{@subject.name}.log"))
      @app = app
      @free_focus = false
      @backend.open(app, test, left(deadline))
      settle(deadline)
      test.steps.each do |step|
        check_stop
        raise Failure.new("line #{step.line}: case timed out after #{test.timeout.total_seconds}s") if Time.instant >= deadline
        begin
          perform(step, test, app, dir, deadline)
        rescue ex : Failure
          raise ex
        rescue ex : StepError
          raise Failure.new("line #{step.line}: #{ex.message}")
        end
      end
      Result.new(test, true, nil, Time.instant - started)
    rescue Poltergeist::Stopped
      abort_run(STOPPED)
    rescue ex : Failure | StepError
      Result.new(test, false, ex.message.to_s, Time.instant - started)
    ensure
      @input.release_all
      if app
        @backend.finish(app) rescue nil
        app.wait(1.second) unless app.exited?
        app.stop
      end
      @subject.cleanup(dir) rescue nil
      @app = nil
    end
  end

  private def left(deadline : Time::Instant) : Time::Span
    Math.max(deadline - Time.instant, Time::Span.zero)
  end

  private def perform(step : Case::Step, test : Case, app : App, dir : String, deadline : Time::Instant) : Nil
    at = "line #{step.line}"
    case step
    in Case::Steps::Expect
      unless app.expect(step.text, left(deadline))
        last = app.skipped.try { |line| ", the last was #{line.inspect}" }
        raise Failure.new("#{at}: no line #{step.text.inspect} from the fifo#{last}")
      end
    in Case::Steps::Type
      @backend.focus unless @free_focus
      @input.type(step.text)
    in Case::Steps::Key
      @backend.focus unless @free_focus
      step.combos.each { |combo| @input.combo(combo) }
    in Case::Steps::Hold
      @backend.focus unless @free_focus
      @input.key(step.key, step.down)
    in Case::Steps::Move
      @input.move(step.x, step.y)
    in Case::Steps::Click
      step.target.try { |target| point(target, at, deadline) }
      @input.click(Input.button(step.button), step.count)
    in Case::Steps::Button
      b = Input.button(step.button)
      step.down ? @input.button_down(b) : @input.button_up(b)
    in Case::Steps::Drag
      @input.drag({step.x1, step.y1}, {step.x2, step.y2}, Input.button(step.button))
    in Case::Steps::Scroll
      @input.scroll(step.dy, step.dx)
    in Case::Steps::Swipe
      @input.swipe(step.dy, step.dx)
    in Case::Steps::Preedit
      @backend.preedit(step.text)
    in Case::Steps::Commit
      @backend.commit(step.text)
    in Case::Steps::Sleep
      sleep step.time
    in Case::Steps::Settle
      settle(deadline)
    in Case::Steps::Blinks
      blinks(step)
    in Case::Steps::Steady
      steady(step)
    in Case::Steps::Changes
      changes(step)
    in Case::Steps::Shoot
      shoot(step, test, dir, deadline)
    in Case::Steps::Clipboard
      clipboard(step, deadline)
    in Case::Steps::Copy
      @backend.copy(step.text)
    in Case::Steps::Resize
      @backend.resize(step.width, step.height)
      settle(deadline)
    in Case::Steps::Title
      title(step.text, deadline) || raise Failure.new("#{at}: title is #{@backend.title.inspect}, expected #{step.text.inspect}")
    in Case::Steps::WindowState
      window_state(step.state, deadline) ||
        raise Failure.new("#{at}: the window is #{@backend.window_state || "gone"}, expected #{step.state}")
    in Case::Steps::Unfocus
      @backend.unfocus
    in Case::Steps::FreeFocus
      @free_focus = true
      @backend.free_focus
    in Case::Steps::Focus
      @free_focus = false
      @backend.focus
    in Case::Steps::Attention
      attention(deadline) || raise Failure.new("#{at}: the window asked for no attention")
    in Case::Steps::Reserved
      reserved(step.edge, deadline) ||
        raise Failure.new("#{at}: docks keep #{@backend.reserved.join(" ")} pixels (top right bottom left) off the screen's edges, #{@reserved.try(&.join(" "))} at the start; expected #{step.edge == "none" ? "no change" : "more on the #{step.edge}"}")
    in Case::Steps::Close
      @backend.close_window
      app.wait(left(deadline)) || raise Failure.new("#{at}: #{@subject.name} did not exit after close")
    in Case::Steps::Exit
      status = app.wait(left(deadline)) || raise Failure.new("#{at}: #{@subject.name} did not exit")
      if (code = step.code) && status.exit_code? != code
        raise Failure.new("#{at}: exit status #{status.exit_code? || status}, expected #{code}")
      end
    in Case::Steps::See
      judge = judge(at)
      p = judge.see(settle(deadline), step.text)
      raise Failure.new("#{at}: does not see #{step.text.inspect} (#{verdict(p, judge)})") if p < judge.threshold
    in Case::Steps::Point
      point(step.text, at, deadline)
    end
  end

  # Captures until two frames in a row are equal; returns the last one.
  private def judge(at : String) : Judge
    Harness.judge || raise Failure.new(%(#{at}: no judge; require "poltergeist/harness/jev"))
  end

  private def verdict(probability : Float64, judge : Judge) : String
    "p=#{probability.round(2)}, needs #{judge.threshold}"
  end

  # Moves the pointer to the center of what the judge finds as *target*.
  private def point(target : String, at : String, deadline : Time::Instant) : Nil
    judge = judge(at)
    p, x, y = judge.find(settle(deadline), target)
    raise Failure.new("#{at}: cannot find #{target.inspect} (#{verdict(p, judge)})") if p < judge.threshold
    client = @backend.client
    @input.move((x * client.width).round.to_i32, (y * client.height).round.to_i32)
  end

  private def settle(deadline : Time::Instant) : Image
    last = @backend.shot
    loop do
      sleep 60.milliseconds
      check_stop
      now = @backend.shot
      return now if now == last
      raise Failure.new("the window does not stop changing") if Time.instant >= deadline
      last = now
    end
  end

  # Passes once the window has changed and come back to a look it had,
  # as blinking text or a blinking cursor does.
  private def blinks(step : Case::Steps::Blinks) : Nil
    seen = [@backend.shot]
    until_time = Time.instant + step.time
    while Time.instant < until_time
      sleep 40.milliseconds
      check_stop
      now = @backend.shot
      next if now == seen.last
      return if seen.any? { |s| s == now }
      seen << now
    end
    raise Failure.new("line #{step.line}: the window #{seen.size == 1 ? "did not change" : "changed but did not come back"} within #{step.time.total_milliseconds.to_i} ms")
  end

  # Passes when the window does not change for the step's time.
  private def steady(step : Case::Steps::Steady) : Nil
    first = @backend.shot
    until_time = Time.instant + step.time
    while Time.instant < until_time
      sleep 40.milliseconds
      check_stop
      raise Failure.new("line #{step.line}: the window changed within #{step.time.total_milliseconds.to_i} ms") unless @backend.shot == first
    end
  end

  private def changes(step : Case::Steps::Changes) : Nil
    first = @backend.shot
    until_time = Time.instant + step.time
    while Time.instant < until_time
      sleep 20.milliseconds
      check_stop
      return unless @backend.shot == first
    end
    raise Failure.new("line #{step.line}: the window did not change within #{step.time.total_milliseconds.to_i} ms")
  end

  private def shoot(step : Case::Steps::Shoot, test : Case, dir : String, deadline : Time::Instant) : Nil
    actual = settle(deadline)
    actual_path = File.join(dir, "#{step.name}.png")
    if @options.update
      golden = File.join(test.goldens(@options.mode), "#{step.name}.png")
      Dir.mkdir_p(File.dirname(golden))
      actual.write(golden)
      return
    end
    golden = test.golden(step.name, @options.mode)
    actual.write(actual_path)
    unless File.exists?(golden)
      raise Failure.new("line #{step.line}: no golden #{golden} (run with -u to accept #{actual_path})")
    end
    result = actual.compare(Image.read(golden), step.tolerance, step.masks)
    return if result.differing <= step.pixels
    diff_path = File.join(dir, "#{step.name}.diff.png")
    result.diff.try(&.write(diff_path))
    detail = result.diff ? "#{result.differing} of #{result.total} pixels differ, see #{diff_path}" : "size differs from the golden"
    raise Failure.new("line #{step.line}: shot #{step.name}: #{detail}")
  end

  private def clipboard(step : Case::Steps::Clipboard, deadline : Time::Instant) : Nil
    stop = Math.min(deadline, Time.instant + 3.seconds)
    loop do
      last = @backend.clipboard
      return if last == step.text
      if Time.instant >= stop
        raise Failure.new("line #{step.line}: clipboard is #{last.inspect}, expected #{step.text.inspect}")
      end
      sleep 100.milliseconds
    end
  end

  # Waits up to 3 s for docks to keep more of *edge* off than at the
  # case's start, or for *none* no more than then.
  private def reserved(edge : String, deadline : Time::Instant) : Bool
    start = @reserved || return false
    index = {"top", "right", "bottom", "left"}.index(edge)
    stop = Math.min(deadline, Time.instant + 3.seconds)
    loop do
      now = @backend.reserved
      return true if index ? now[index] > start[index] : now == start
      return false if Time.instant >= stop
      sleep 50.milliseconds
    end
  end

  private def attention(deadline : Time::Instant) : Bool
    stop = Math.min(deadline, Time.instant + 3.seconds)
    loop do
      return true if @backend.attention?
      return false if Time.instant >= stop
      sleep 100.milliseconds
    end
  end

  private def window_state(state : String, deadline : Time::Instant) : Bool
    stop = Math.min(deadline, Time.instant + 3.seconds)
    loop do
      return true if @backend.window_state == state
      return false if Time.instant >= stop
      sleep 100.milliseconds
    end
  end

  private def title(text : String, deadline : Time::Instant) : Bool
    stop = Math.min(deadline, Time.instant + 3.seconds)
    loop do
      return true if @backend.title == text
      return false if Time.instant >= stop
      sleep 100.milliseconds
    end
  end
end
