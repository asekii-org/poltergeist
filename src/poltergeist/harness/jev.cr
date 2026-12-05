require "jev-sdk"
require "../harness"

# Answers the `see`, `point` and `click … on` steps of the harness with
# TypeSafe's Jev model. Requiring `poltergeist/harness/jev` makes a default
# one the harness's judge; the app's shard must depend on `jev-sdk`.
#
# The default client reads `TYPESAFE_API_KEY` when the first such step runs.
# Assign another to set the threshold or the client:
#
# ```
# require "poltergeist/harness/jev"
#
# Poltergeist::Harness.judge = Poltergeist::Harness::Jev.new(0.95, Jev::Client.new(model: "jev-latest"))
# ```
class Poltergeist::Harness::Jev < Poltergeist::Harness::Judge
  private SCREEN = "<screen>"

  @client : ::Jev::Client?

  # Creates a judge that counts answers at or above *threshold* as yes and
  # asks through *client*, by default a `Jev::Client.new` made on first use.
  def initialize(threshold : Float64 = 0.9, @client : ::Jev::Client? = nil)
    super(threshold)
  end

  # :nodoc:
  def see(image : Image, statement : String) : Float64
    answer = ask(image, {"see" => ::Jev::Noul.new(instructions: statement)})
    noul(answer, "see")
  end

  # :nodoc:
  def find(image : Image, target : String) : {Float64, Float64, Float64}
    answer = ask(image, {
      "present" => ::Jev::Noul.new(instructions: "#{target} is visible."),
      "where"   => ::Jev::Box.new(instructions: target),
    })
    box = (answer.boxes["where"]? || raise Error.new("Jev gave no box")).box
    {noul(answer, "present"), (box.left + box.right) / 2, (box.top + box.bottom) / 2}
  end

  private def noul(answer : ::Jev::SystemOneResponse, name : String) : Float64
    (answer.nouls[name]? || raise Error.new("Jev gave no answer")).noul
  end

  private def ask(image : Image, questions : Hash) : ::Jev::SystemOneResponse
    png = IO::Memory.new
    image.write(png)
    client.system_one(SCREEN, questions, assets: {SCREEN => ::Jev::Image.new(png.to_slice)}, danger_zone_images: true)
  rescue ex : ::Jev::Error | IO::Error
    raise Error.new("Jev: #{ex.message}")
  end

  private def client : ::Jev::Client
    @client ||= ::Jev::Client.new
  end
end

Poltergeist::Harness.judge ||= Poltergeist::Harness::Jev.new
