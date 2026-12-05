require "./spec_helper"

describe Poltergeist::Harness do
  it "fails on a missing cases file" do
    Poltergeist::Harness.run(["-c", "/nonexistent/cases.yml"], TestTerminal.new).should eq(2)
  end
end
