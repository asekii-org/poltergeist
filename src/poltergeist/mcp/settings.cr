# :nodoc:
# What the user set through the environment; the plugin passes its options
# this way. An empty value is unset.
module Poltergeist::MCP::Settings
  # Returns the size of nested sessions that name none.
  def self.size : {Int32, Int32}
    {number("POLTERGEIST_WIDTH", 1280), number("POLTERGEIST_HEIGHT", 800)}
  end

  # Returns the keyboard layout of nested sessions that name none.
  def self.layout : String
    ENV["POLTERGEIST_LAYOUT"]?.presence || "us"
  end

  # Returns whether programs in nested sessions that do not say are asked to
  # report their controls.
  def self.accessibility? : Bool
    ENV["POLTERGEIST_ACCESSIBILITY"]? != "off"
  end

  # Returns whether nested sessions that do not say are shown as a window.
  def self.visible? : Bool
    ENV["POLTERGEIST_VISIBLE"]? == "on"
  end

  # Returns whether live sessions may be opened.
  def self.live? : Bool
    ENV["POLTERGEIST_LIVE"]? != "off"
  end

  # Returns where a client's interface expects the stream of `Viewer`; nil
  # when it asks the tool `viewer` instead.
  def self.socket : String?
    ENV["POLTERGEIST_SOCKET"]?.presence
  end

  private def self.number(name : String, default : Int32) : Int32
    ENV[name]?.try(&.to_f?).try(&.to_i) || default
  end
end
