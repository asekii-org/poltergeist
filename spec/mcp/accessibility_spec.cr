require "../spec_helper"
require "../../src/poltergeist/mcp"

private alias Accessibility = Poltergeist::MCP::Accessibility

private def rect(x : Int32, y : Int32, width : Int32, height : Int32) : Poltergeist::Harness::Rect
  Poltergeist::Harness::Rect.new(x, y, width, height)
end

private def node(role : String, name : String, area : Poltergeist::Harness::Rect, parent : Accessibility::Node? = nil,
                 state : Accessibility::State = Accessibility::State::Showing) : Accessibility::Node
  Accessibility::Node.new({":1.1", "/#{role}/#{name}"}, parent, role, name, state, area, [] of Accessibility::Ref)
end

private def view(width : Int32 = 640, height : Int32 = 400) : Poltergeist::MCP::View
  Poltergeist::MCP::View.new("1", "app", "Title", 1, rect(100, 50, width, height), true, "normal")
end

describe Accessibility do
  it "places controls by the window's origin and the scale of a page" do
    window = node("frame", "Title", rect(0, 0, 660, 420))
    page = node("document web", "", rect(20, 200, 1280, 600), window)
    tree = Accessibility::Tree.new(view, window, [] of Accessibility::Node, {10, 10}, true, 2.0)
    tree.place(node("button", "Reload", rect(88, 56, 34, 34), window)).should eq(rect(178, 96, 34, 34))
    tree.place(node("button", "Press", rect(620, 594, 240, 80), page)).should eq(rect(400, 337, 120, 40))
  end

  it "tells windows of one program apart by title, size and focus" do
    one = node("frame", "One", rect(0, 0, 640, 400))
    two = node("frame", "Title", rect(0, 0, 300, 200))
    Accessibility.choose([one], view).should be(one)
    Accessibility.choose([one, two], view).should be(two)
    Accessibility.choose([one, node("frame", "Two", rect(0, 0, 300, 200))], view).should be(one)
    focused = node("frame", "Title", rect(0, 0, 640, 400), state: Accessibility::State::Active)
    Accessibility.choose([node("frame", "Title", rect(0, 0, 640, 400)), focused], view).should be(focused)
    expect_raises(Poltergeist::MCP::Failure, /several windows/) { Accessibility.choose([one, one], view) }
    Accessibility.choose([] of Accessibility::Node, view).should be_nil
  end

  it "matches names as people cite them" do
    control = Accessibility::Control.new(node("menu item", "Open  Recent…", rect(0, 0, 9, 9)), rect(0, 0, 9, 9), true)
    {"open recent" => true, "menu item open recent" => true, "recent" => false, "open" => false, "menu item" => false}.each do |wanted, named|
      Accessibility.names?(control, wanted).should eq(named)
    end
    Accessibility.normal(" Open  Recent... ").should eq("open recent")
    Accessibility.normal(%(menu item "Open Recent…")).should eq("menu item open recent")
    Accessibility.normal(%(Say "hi" to)).should eq(%(say "hi" to))
  end
end
