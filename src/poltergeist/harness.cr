require "../poltergeist"
require "./harness/cli"
require "./harness/terminal"

# Live-tests a GUI app: starts it per test case on KDE Plasma or in a
# nested sway, replays input and compares window screenshots with goldens.
# The cases file format is in guides/harness.md.
#
# ```
# require "poltergeist/harness"
#
# exit Poltergeist::Harness.run(ARGV, MyApp.new)
# ```
module Poltergeist::Harness
  # Runs the command line *args* against *subject*; returns the exit
  # status.
  def self.run(args : Array(String), subject : Subject) : Int32
    CLI.run(args, subject)
  end
end
