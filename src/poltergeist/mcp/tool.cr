require "json"

module Poltergeist::MCP
  # :nodoc:
  # A failure the agent can act on; its message is the tool's answer.
  class Failure < Exception
  end

  # :nodoc:
  # One tool: its declaration and what it does.
  #
  # *properties* are the JSON schemas of its arguments; *reads* marks a tool
  # that changes nothing. *app* keeps a tool from the model: the client's own
  # interface calls it, and it is answered at once, even during another call.
  class Tool
    alias Handler = Proc(Sessions, Args, Reply, Nil)

    getter name : String
    getter? app : Bool

    @properties : JSON::Any

    def initialize(@name : String, @description : String, properties : String, @required : Array(String) = [] of String,
                   *, @reads : Bool = false, @destroys : Bool = false, @app : Bool = false, &@handler : Handler)
      @properties = JSON.parse(properties)
    end

    def call(sessions : Sessions, args : Args, reply : Reply) : Nil
      args.allow(@properties.as_h.keys)
      recorder = recorder(sessions, args)
      # before it runs: what a window was called is gone once it closed
      step = recorder.try(&.prepare(name, args.values.dup))
      @handler.call(sessions, args, reply)
      recorder.try(&.add(step)) if step
    ensure
      sessions.all.each(&.desktop.touch) unless @reads
    end

    # Returns the recorder of the session the call is about, when that is
    # recorded and this tool does something a macro repeats.
    private def recorder(sessions : Sessions, args : Args) : Recorder?
      return unless Recorder::TOOLS.includes?(@name)
      id = args.string?("session")
      session = id ? sessions.all.find(&.id.== id) : (sessions.all.first? if sessions.all.size == 1)
      session.try(&.recorder)
    end

    def to_json(json : JSON::Builder) : Nil
      json.object do
        json.field "name", @name
        json.field "description", @description
        json.field "inputSchema" do
          json.object do
            json.field "type", "object"
            json.field "properties", @properties
            json.field "required", @required
            json.field "additionalProperties", false
          end
        end
        json.field "annotations" do
          json.object do
            json.field "readOnlyHint", @reads
            json.field "destructiveHint", @destroys
            json.field "openWorldHint", false
          end
        end
        json.field("_meta", {ui: {visibility: ["app"]}}) if @app
      end
    end
  end

  # :nodoc:
  # The arguments of a tool call or of one input step, read by type.
  struct Args
    getter values : Hash(String, JSON::Any)

    def initialize(@values : Hash(String, JSON::Any), @subject : String = "")
    end

    # Raises for arguments that are not in *names*.
    def allow(names : Enumerable(String)) : Nil
      unknown = @values.keys.reject { |key| names.includes?(key) }
      fail("unknown #{unknown.join(", ")}; it takes #{names.join(", ")}") unless unknown.empty?
    end

    def has?(name : String) : Bool
      !@values[name]?.try(&.raw).nil?
    end

    def string?(name : String) : String?
      value(name) { |any| any.as_s? || fail("#{name} must be a string") }
    end

    def string(name : String) : String
      string?(name) || missing(name)
    end

    def int?(name : String) : Int32?
      value(name) do |any|
        number = any.as_f? || any.as_i64?.try(&.to_f) || fail("#{name} must be a number")
        fail("#{name} is out of range") unless number.abs < Int32::MAX
        number.round.to_i32
      end
    end

    def int(name : String) : Int32
      int?(name) || missing(name)
    end

    def float?(name : String) : Float64?
      value(name) { |any| any.as_f? || any.as_i64?.try(&.to_f) || fail("#{name} must be a number") }
    end

    def bool(name : String, default : Bool = false) : Bool
      found = value(name) { |any| any.as_bool?.nil? ? fail("#{name} must be true or false") : any }
      found ? found.as_bool : default
    end

    # Returns one of *choices*.
    def choice(name : String, choices : Enumerable(String), default : String) : String
      chosen = string?(name) || default
      fail("#{name} must be one of #{choices.join(", ")}") unless choices.includes?(chosen)
      chosen
    end

    # Returns a duration given as a number of seconds, at most *limit*.
    def seconds(name : String, default : Float64, limit : Float64) : Time::Span
      given = float?(name) || default
      fail("#{name} must be 0 to #{limit.to_i} seconds") unless 0 <= given <= limit
      given.seconds
    end

    def ints(name : String) : Array(Int32)
      list(name).map { |any| any.as_i? || fail("#{name} must hold whole numbers") }
    end

    def strings(name : String) : Array(String)
      list(name).map { |any| any.as_s? || fail("#{name} must hold strings") }
    end

    def map(name : String) : Hash(String, String)
      found = value(name) { |any| any.as_h? || fail("#{name} must be an object") }
      return {} of String => String unless found
      found.transform_values { |any| any.as_s? || fail("#{name} must map to strings") }
    end

    # Returns the numbers of an array of *size* numbers.
    def numbers?(name : String, size : Int32) : Array(Float64)?
      value(name) { |any| numbers(any, name, size) }
    end

    # Returns the points of an array of [x, y] pairs.
    def points(name : String) : Array({Float64, Float64})
      list(name).map do |any|
        pair = numbers(any, "each of #{name}", 2)
        {pair[0], pair[1]}
      end
    end

    # Returns the objects of an array, each to be read on its own.
    def objects(name : String) : Array(Args)
      list(name).map_with_index(1) do |any, index|
        Args.new(any.as_h? || fail("#{name} must hold objects"), "step #{index}: ")
      end
    end

    def fail(message : String) : NoReturn
      raise Failure.new("#{@subject}#{message}")
    end

    private def list(name : String) : Array(JSON::Any)
      value(name) { |any| any.as_a? || fail("#{name} must be an array") } || [] of JSON::Any
    end

    private def numbers(any : JSON::Any, name : String, size : Int32) : Array(Float64)
      found = any.as_a?.try(&.map { |each| each.as_f? || each.as_i64?.try(&.to_f) || fail("#{name} must hold numbers") })
      fail("#{name} must be an array of #{size} numbers") unless found && found.size == size
      found
    end

    private def missing(name : String) : NoReturn
      fail("#{name} is required")
    end

    private def value(name : String, & : JSON::Any -> T) : T? forall T
      any = @values[name]?
      return if any.nil? || any.raw.nil?
      yield any
    end
  end

  # :nodoc:
  # What a tool call answers: texts and pictures, in order.
  class Reply
    @parts = [] of String | Bytes

    # Set when the client gave up on the call.
    setter cancelled = false
    # The call this one is a part of.
    @whole : Reply?

    def initialize(@whole : Reply? = nil)
    end

    def cancelled? : Bool
      @cancelled || (@whole.try(&.cancelled?) || false)
    end

    # Returns a reply for a part of this call: cancelled with it, but what
    # it is told goes nowhere.
    def quiet : Reply
      Reply.new(self)
    end

    def text(text : String) : Nil
      @parts << text
    end

    def picture(png : Bytes) : Nil
      @parts << png
    end

    # Sleeps for *span*; raises once the client gave up on the call.
    def wait(span : Time::Span) : Nil
      deadline = Time.instant + span
      loop do
        raise Failure.new("cancelled") if cancelled?
        left = deadline - Time.instant
        return unless left.positive?
        sleep Math.min(left, 100.milliseconds)
      end
    end

    # Writes the texts, without the pictures.
    def to_s(io : IO) : Nil
      @parts.select(String).join(io, '\n')
    end

    def to_json(json : JSON::Builder, failed : Bool) : Nil
      json.object do
        json.field "content" do
          json.array do
            @parts.each do |part|
              json.object do
                case part
                in String
                  json.field "type", "text"
                  json.field "text", part.scrub
                in Bytes
                  json.field "type", "image"
                  json.field "data", Base64.strict_encode(part)
                  json.field "mimeType", "image/png"
                end
              end
            end
          end
        end
        json.field "isError", failed
      end
    end
  end
end
