require "http"
require "json"
require "../harness"

# Answers the `see`, `point` and `click … on` steps of the harness with
# TypeSafe's Jev model. Requiring `poltergeist/harness/jev` makes a default
# one the harness's judge.
#
# Settings left out are read from the environment when the first such step
# runs: `TYPESAFE_API_KEY` (required), `TYPESAFE_DEFAULT_MODEL` (default
# `jev-latest`) and `TYPESAFE_BASE_URL` (default `https://api.typesafe.ai`).
# Assign another judge to change them or the threshold:
#
# ```
# require "poltergeist/harness/jev"
#
# Poltergeist::Harness.judge = Poltergeist::Harness::Jev.new(0.8, model: "jev-latest")
# ```
class Poltergeist::Harness::Jev < Poltergeist::Harness::Judge
  private SCREEN = "<screen>"
  # Jev rejects images with a side outside this range.
  private SIDES = 280..1568
  # Waits before each retry of a request that failed for a passing reason.
  private BACKOFF = {0.5.seconds, 2.seconds}

  # Creates a judge that counts answers at or above *threshold* as yes and
  # asks Jev with *api_key*, *model* and *base_url*.
  def initialize(threshold : Float64 = 0.7, *, @api_key : String? = nil, @model : String? = nil,
                 @base_url : String? = nil)
    super(threshold)
  end

  # :nodoc:
  def see(image : Image, statement : String) : Float64
    noul(ask(image, {"see" => noul_question(statement)}), "see")
  end

  # :nodoc:
  def find(image : Image, target : String) : {Float64, Float64, Float64}
    answers = ask(image, {
      "present" => noul_question("#{target} is visible."),
      "where"   => {"type" => "box", "instructions" => target},
    })
    box = answers["where"]?.try(&.["box"]?) || raise Error.new("Jev gave no box")
    left, right, top, bottom = {"left", "right", "top", "bottom"}.map { |edge| box[edge].as_f }
    {noul(answers, "present"), (left + right) / 2, (top + bottom) / 2}
  rescue KeyError | TypeCastError
    raise Error.new("Jev gave a malformed box")
  end

  private def noul_question(statement : String) : Hash(String, String)
    {"type" => "noul", "instructions" => statement}
  end

  private def noul(answers : Hash(String, JSON::Any), name : String) : Float64
    answers[name]?.try(&.["noul"]?).try(&.as_f?) || raise Error.new("Jev gave no answer")
  end

  # Sends *questions* about *image* and returns the answers by name.
  private def ask(image : Image, questions : Hash(String, Hash(String, String))) : Hash(String, JSON::Any)
    png = IO::Memory.new
    fit(image).write(png)
    body, content_type = encode(questions, png.to_slice)
    JSON.parse(post(body, content_type).body)["answers"].as_h
  rescue ex : JSON::ParseException | KeyError | TypeCastError
    raise Error.new("Jev: malformed response (#{ex.message})")
  end

  private def encode(questions : Hash(String, Hash(String, String)), png : Bytes) : {String, String}
    request = {
      model:     @model || ENV["TYPESAFE_DEFAULT_MODEL"]? || "jev-latest",
      state:     SCREEN,
      questions: questions,
      assets:    {SCREEN => {type: "image", format: "png", part: SCREEN}},
    }.to_json
    io = IO::Memory.new
    content_type = ""
    HTTP::FormData.build(io) do |form|
      content_type = form.content_type
      form.field("request", request, HTTP::Headers{"Content-Type" => "application/json"})
      form.file(SCREEN, IO::Memory.new(png), HTTP::FormData::FileMetadata.new(filename: "screen.png"),
        HTTP::Headers{"Content-Type" => "image/png"})
    end
    {io.to_s, content_type}
  end

  # Posts *body*, retrying connection failures, timeouts, rate limits and
  # server errors.
  private def post(body : String, content_type : String) : HTTP::Client::Response
    base = URI.parse((@base_url || ENV["TYPESAFE_BASE_URL"]? || "https://api.typesafe.ai").strip.rstrip('/'))
    headers = HTTP::Headers{
      "Authorization"               => "Bearer #{api_key}",
      "Accept"                      => "application/json",
      "Content-Type"                => content_type,
      "User-Agent"                  => "poltergeist/#{Poltergeist::VERSION}",
      "TypeSafe-Danger-Zone-Images" => "true",
    }
    outcome = send(base, headers, body)
    BACKOFF.each do |wait|
      break unless transient?(outcome)
      sleep wait
      outcome = send(base, headers, body)
    end
    case outcome
    in IO::Error
      raise Error.new("Jev: #{outcome.message}")
    in HTTP::Client::Response
      return outcome if outcome.success?
      raise Error.new("Jev: HTTP #{outcome.status_code}#{reason(outcome)}")
    end
  end

  private def send(base : URI, headers : HTTP::Headers, body : String) : HTTP::Client::Response | IO::Error
    HTTP::Client.new(base) do |client|
      client.connect_timeout = 10.seconds
      client.read_timeout = 60.seconds
      client.post("#{base.path}/v1/systemone", headers, body)
    end
  rescue ex : IO::Error
    ex
  end

  private def transient?(outcome : HTTP::Client::Response | IO::Error) : Bool
    case outcome
    in IO::Error              then true
    in HTTP::Client::Response then outcome.status_code.in?(408, 429) || outcome.status_code >= 500
    end
  end

  # Returns the reason the API gave for a failed *response*, after a colon.
  private def reason(response : HTTP::Client::Response) : String
    json = JSON.parse(response.body)
    message = (json["detail"]?.try(&.["message"]?) || json["message"]?).try(&.as_s?)
    message ? ": #{message}" : ""
  rescue JSON::ParseException | TypeCastError
    ""
  end

  private def api_key : String
    key = @api_key || ENV["TYPESAFE_API_KEY"]?
    raise Error.new("Jev: TYPESAFE_API_KEY is not set") if key.nil? || key.blank?
    key
  end

  # Scales *image* so both sides lie in `SIDES`, keeping its aspect ratio
  # where the range allows. Answers are fractions of the image, so they
  # stay valid for the original.
  private def fit(image : Image) : Image
    w, h = image.width, image.height
    factor = if Math.min(w, h) < SIDES.begin
               SIDES.begin / Math.min(w, h)
             elsif Math.max(w, h) > SIDES.end
               SIDES.end / Math.max(w, h)
             else
               return image
             end
    image.scale((w * factor).round.to_i.clamp(SIDES), (h * factor).round.to_i.clamp(SIDES))
  end
end

Poltergeist::Harness.judge ||= Poltergeist::Harness::Jev.new
