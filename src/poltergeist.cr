require "json"
require "socket"
require "file_utils"
require "uri"
require "compress/zlib"
require "digest/crc32"
require "wayland"

# Keyboards and pointers that test programs drive, in a compositor of their
# own.
#
# ```
# Poltergeist::Nested.open(800, 600) do |session|
#   session.export
#   # start the program under test, then:
#   session.keyboard.type("hello")
#   session.pointer.move_to(100, 50)
#   session.pointer.click
# end
# ```
module Poltergeist
  VERSION = {{ `shards version #{__DIR__}`.chomp.stringify }}

  # Raised when the compositor cannot be started, reached or driven.
  class Error < Exception
  end
end

require "./poltergeist/lib"
require "./poltergeist/input"
require "./poltergeist/keymap"
require "./poltergeist/keyboard"
require "./poltergeist/pointer"
require "./poltergeist/client"
require "./poltergeist/window"
require "./poltergeist/sway"
require "./poltergeist/virtual"
require "./poltergeist/fd"
require "./poltergeist/agent"
require "./poltergeist/clipboard"
require "./poltergeist/screenshot"
require "./poltergeist/input_method"
require "./poltergeist/drag"
require "./poltergeist/nested"
require "./poltergeist/uinput"
require "./poltergeist/live"
