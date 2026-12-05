require "./spec_helper"
require "../../src/poltergeist/harness/jev"

# Answers every request with *body* and keeps the requests.
private class FakeTransport < Jev::Transport
  getter requests = [] of {HTTP::Headers, String}

  def initialize(@body : String)
  end

  def exec(method : String, uri : URI, headers : HTTP::Headers, body : Bytes?, timeout : Float64,
           cancellation_token : Jev::CancellationToken) : HTTP::Client::Response
    @requests << {headers, String.new(body || Bytes.empty)}
    HTTP::Client::Response.new(200, @body, HTTP::Headers{"Content-Type" => "application/json"})
  end
end

private def judge(answers : String) : {Poltergeist::Harness::Jev, FakeTransport}
  transport = FakeTransport.new(%({"model":"jev","answers":#{answers},"usage":{}}))
  client = Jev::Client.new(api_key: "key", transport: transport, compression: Jev::Compression::None)
  {Poltergeist::Harness::Jev.new(0.8, client), transport}
end

private def screen : Poltergeist::Harness::Image
  Poltergeist::Harness::Image.new(4, 2, Bytes.new(32, 255u8))
end

describe Poltergeist::Harness::Jev do
  it "becomes the harness's judge when required" do
    Poltergeist::Harness.judge.should be_a(Poltergeist::Harness::Jev)
  end

  it "asks a noul about the screenshot for see" do
    jev, transport = judge(%({"see":{"type":"noul","noul":0.93}}))
    jev.see(screen, "The window is white.").should eq(0.93)
    headers, body = transport.requests.first
    headers["TypeSafe-Danger-Zone-Images"].should eq("true")
    body.should contain("The window is white.")
    body.should contain("<screen>")
  end

  it "returns the presence and the box center for find" do
    box = %({"type":"box","box":{"top":0.2,"bottom":0.4,"left":0.5,"right":0.7},"confidence":0.9})
    jev, _ = judge(%({"present":{"type":"noul","noul":0.97},"where":#{box}}))
    p, x, y = jev.find(screen, "the OK button")
    p.should eq(0.97)
    x.should be_close(0.6, 1e-9)
    y.should be_close(0.3, 1e-9)
  end

  it "turns missing answers and API failures into judge errors" do
    jev, _ = judge("{}")
    expect_raises(Poltergeist::Harness::Judge::Error, "Jev gave no answer") { jev.see(screen, "x") }
    expect_raises(Poltergeist::Harness::Judge::Error, "Jev gave no box") { jev.find(screen, "x") }
  end

  it "rejects thresholds outside 0 to 1" do
    expect_raises(ArgumentError) { Poltergeist::Harness::Jev.new(1.5) }
  end
end
