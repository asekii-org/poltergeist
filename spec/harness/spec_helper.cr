require "spec"
require "../../src/poltergeist/harness"

class TestTerminal < Poltergeist::Harness::Terminal
  def name : String
    "term"
  end

  def arguments(options : Options, app_id : String) : Array(String)
    ["-g", "#{options.cols}x#{options.rows}", "-c", app_id, "-e", "sh", "-c", options.command]
  end

  def default_font(test : Poltergeist::Harness::Case) : String?
    test.resolve("fonts/Default.ttf")
  end
end
