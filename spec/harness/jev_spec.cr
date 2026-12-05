require "./spec_helper"
require "../../src/poltergeist/harness/jev"

require "http/server"

# Answers Jev requests with *replies* in order, repeating the last, and
# keeps the requests.
private class FakeJev
  getter requests = [] of {HTTP::Headers, String}
  getter url : String

  def initialize(replies : Array({Int32, String}))
    server = HTTP::Server.new do |context|
      @requests << {context.request.headers, context.request.body.try(&.gets_to_end) || ""}
      status, body = replies.size > 1 ? replies.shift : replies.first
      context.response.status_code = status
      context.response.content_type = "application/json"
      context.response.print(body)
    end
    @url = "http://#{server.bind_unused_port}"
    spawn { server.listen }
  end
end

private def judge(answers : String) : {Poltergeist::Harness::Jev, FakeJev}
  fake({200, %({"model":"jev","answers":#{answers},"usage":{}})})
end

private def fake(*replies : {Int32, String}) : {Poltergeist::Harness::Jev, FakeJev}
  server = FakeJev.new(replies.to_a)
  {Poltergeist::Harness::Jev.new(0.8, api_key: "key", base_url: server.url), server}
end

private def screen : Poltergeist::Harness::Image
  Poltergeist::Harness::Image.new(4, 2, Bytes.new(32, 255u8))
end

describe Poltergeist::Harness::Jev do
  it "becomes the harness's judge when required" do
    Poltergeist::Harness.judge.should be_a(Poltergeist::Harness::Jev)
  end

  it "asks a noul about the screenshot for see" do
    jev, server = judge(%({"see":{"type":"noul","noul":0.93}}))
    jev.see(screen, "The window is white.").should eq(0.93)
    headers, body = server.requests.first
    headers["TypeSafe-Danger-Zone-Images"].should eq("true")
    headers["Authorization"].should eq("Bearer key")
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

  it "reports the reason the API gives for a failure" do
    jev, _ = fake({400, %({"detail":{"error_type":"api_usage_error","message":"Invalid image request."}})})
    expect_raises(Poltergeist::Harness::Judge::Error, "Jev: HTTP 400: Invalid image request.") { jev.see(screen, "x") }
  end

  it "retries server errors" do
    jev, server = fake({503, "{}"}, {200, %({"answers":{"see":{"type":"noul","noul":0.9}}})})
    jev.see(screen, "x").should eq(0.9)
    server.requests.size.should eq(2)
  end

  it "scales the screenshot into Jev's 280 to 1568 pixel range" do
    jev, server = judge(%({"see":{"type":"noul","noul":0.5}}))
    jev.see(Poltergeist::Harness::Image.new(150, 60), "x")
    body = server.requests.first[1]
    ihdr = body.byte_index("IHDR") || fail "no PNG header sent"
    size = body.to_slice[ihdr + 4, 8]
    IO::ByteFormat::BigEndian.decode(UInt32, size[0, 4]).should eq(700)
    IO::ByteFormat::BigEndian.decode(UInt32, size[4, 4]).should eq(280)
  end

  it "rejects thresholds outside 0 to 1" do
    expect_raises(ArgumentError) { Poltergeist::Harness::Jev.new(1.5) }
  end
end
