require "base64"
require "json"
require "./machine"
require "./tool"
require "./sessions"
require "./tools/*"

# :nodoc:
# The Model Context Protocol over newline-delimited JSON-RPC 2.0.
#
# Tool calls run one after another on a fiber of their own, so the server
# still answers pings and takes cancellations during a long one.
class Poltergeist::MCP::Server
  PROTOCOL = "2025-06-18"

  TOOLS = Tools::SESSIONS + Tools::PROGRAMS + Tools::WINDOWS + Tools::INPUT + Tools::CLIPBOARD + Tools::MACROS + Tools::APP

  # A tool call; one without an *id* is the server's own and tells *done*.
  private record Call, id : JSON::Any?, name : String, args : Hash(String, JSON::Any), reply : Reply,
    done : Channel(Nil)? = nil

  @calls = Channel(Call).new(64)
  # The replies of the calls that have not been answered, by request id.
  @pending = {} of JSON::Any => Reply

  private getter(sessions : Sessions) { Sessions.new(->close_session(String)) }

  def initialize(@output : IO)
  end

  # Closes session *id*, the only open one when empty, once the calls before
  # are done; returns what the tool says.
  private def close_session(id : String) : String
    args = {} of String => JSON::Any
    args["session"] = JSON::Any.new(id) unless id.empty?
    call = Call.new(nil, "session_close", args, Reply.new, Channel(Nil).new(1))
    @calls.send(call)
    call.done.try(&.receive)
    call.reply.to_s
  end

  # Serves the messages of *input* until it ends or the process is asked to
  # terminate, then closes every session.
  def run(input : IO) : Nil
    # a client may kill the process half a second after the first signal
    {Signal::INT, Signal::TERM, Signal::HUP}.each do |signal|
      signal.trap { exit if sessions.abandon }
    end
    # a client that went away must not kill the process before it cleans up
    Signal::PIPE.ignore
    Reaper.sweep
    spawn { work }
    sessions.viewer if Settings.socket
    while line = input.gets
      receive(line) unless line.blank?
    end
  rescue IO::Error
  ensure
    sessions.abandon
  end

  private def receive(line : String) : Nil
    message = JSON.parse(line).as_h? || return error(nil, -32600, "a message must be an object")
    method = message["method"]?.try(&.as_s?) || return
    params = message["params"]?.try(&.as_h?) || {} of String => JSON::Any
    id = message["id"]?
    if id.nil?
      cancel(params) if method == "notifications/cancelled"
      return
    end
    case method
    when "initialize" then result(id) { |json| describe(json, params) }
    when "ping"       then result(id) { |json| json.object { } }
    when "tools/list" then result(id) { |json| json.object { json.field "tools", TOOLS } }
    when "tools/call"
      call = Call.new(id, params["name"]?.try(&.as_s?) || "",
        params["arguments"]?.try(&.as_h?) || {} of String => JSON::Any, Reply.new)
      @pending[id] = call.reply
      if TOOLS.any? { |tool| tool.name == call.name && tool.app? }
        spawn { answer(call) }
      else
        @calls.send(call)
      end
    else error(id, -32601, "method not found: #{method}")
    end
  rescue ex : JSON::ParseException
    error(nil, -32700, "parse error: #{ex.message}")
  end

  private def describe(json : JSON::Builder, params : Hash(String, JSON::Any)) : Nil
    json.object do
      json.field "protocolVersion", params["protocolVersion"]?.try(&.as_s?) || PROTOCOL
      json.field("capabilities") { json.object { json.field("tools") { json.object { } } } }
      json.field "serverInfo" do
        json.object do
          json.field "name", "poltergeist"
          json.field "version", VERSION
        end
      end
      json.field "instructions", Tools::INSTRUCTIONS
    end
  end

  private def cancel(params : Hash(String, JSON::Any)) : Nil
    params["requestId"]?.try { |id| @pending[id]?.try(&.cancelled = true) }
  end

  private def work : Nil
    while call = @calls.receive?
      answer(call)
    end
  end

  private def answer(call : Call) : Nil
    failed = perform(call)
    call.done.try(&.send(nil))
    id = call.id || return
    @pending.delete(id)
    result(id) { |json| call.reply.to_json(json, failed) } unless call.reply.cancelled?
  end

  # Runs *call*; returns whether it failed.
  private def perform(call : Call) : Bool
    return true if call.reply.cancelled?
    tool = TOOLS.find(&.name.== call.name) || raise Failure.new("unknown tool #{call.name}")
    tool.call(sessions, Args.new(call.args), call.reply)
    false
  rescue ex
    # whatever went wrong ends this call, not the sessions
    call.reply.text(ex.message.presence || ex.class.name)
    true
  end

  private def result(id : JSON::Any, & : JSON::Builder ->) : Nil
    send do |json|
      json.field "id", id
      json.field("result") { yield json }
    end
  end

  private def error(id : JSON::Any?, code : Int32, message : String) : Nil
    send do |json|
      json.field "id", id
      json.field "error" do
        json.object do
          json.field "code", code
          json.field "message", message
        end
      end
    end
  end

  # Writes one message whole: two fibers answer.
  private def send(& : JSON::Builder ->) : Nil
    line = JSON.build do |json|
      json.object do
        json.field "jsonrpc", "2.0"
        yield json
      end
    end
    @output << line << '\n'
    @output.flush
  rescue IO::Error
  end
end
