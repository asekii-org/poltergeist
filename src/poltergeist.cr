require "json"
require "socket"
require "file_utils"
require "uri"
require "compress/zlib"
require "digest/crc32"
require "./poltergeist/wayland"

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

require "./poltergeist/system/lib"
require "./poltergeist/input/input"
require "./poltergeist/input/keymap"
require "./poltergeist/input/keyboard"
require "./poltergeist/input/pointer"
require "./poltergeist/session/client"
require "./poltergeist/session/window"
require "./poltergeist/session/sway"
require "./poltergeist/session/virtual"
require "./poltergeist/system/fd"
require "./poltergeist/session/agent"
require "./poltergeist/data/clipboard"
require "./poltergeist/data/screenshot"
require "./poltergeist/data/change_watch"
require "./poltergeist/data/input_method"
require "./poltergeist/data/drag"
require "./poltergeist/session/nested"
require "./poltergeist/input/uinput"
require "./poltergeist/session/live"
