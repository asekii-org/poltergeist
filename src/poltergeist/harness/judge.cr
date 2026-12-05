require "./image"

# :nodoc:
# Answers questions about window screenshots for the `see`, `point` and
# `click … on` steps. `Poltergeist::Harness::Jev` is the shipped one;
# subclass it to use another model.
abstract class Poltergeist::Harness::Judge
  # Raised when the judge cannot answer.
  class Error < Exception
  end

  # The lowest probability that counts as yes.
  getter threshold : Float64

  def initialize(@threshold : Float64 = 0.9)
    raise ArgumentError.new("threshold #{threshold} is not between 0 and 1") unless 0.0 <= threshold <= 1.0
  end

  # Returns the probability that *statement* holds for *image*.
  abstract def see(image : Image, statement : String) : Float64

  # Returns the probability that *target* is in *image*, and the center of
  # its most likely place as fractions of the image's width and height.
  abstract def find(image : Image, target : String) : {Float64, Float64, Float64}
end

module Poltergeist::Harness
  # Returns or sets the judge of the `see`, `point` and `click … on` steps;
  # nil until `require "poltergeist/harness/jev"` or an assignment.
  class_property judge : Judge? = nil
end
