require "../harness/image"

# :nodoc:
# A screenshot an agent saw: which part of the desktop its pixels show.
record Poltergeist::MCP::Shot, id : Int32, session : String, area : Harness::Rect, width : Int32, height : Int32 do
  # Returns the logical desktop pixel under the picture's pixel *x*, *y*.
  def locate(x : Float64, y : Float64) : {Int32, Int32}
    unless 0 <= x < width && 0 <= y < height
      raise Failure.new("#{x},#{y} is outside screenshot #{id} (#{width}x#{height})")
    end
    {area.x + ((x + 0.5) * area.width / width).to_i32, area.y + ((y + 0.5) * area.height / height).to_i32}
  end

  # Returns the part of the desktop the picture's rectangle touches.
  def locate(x : Float64, y : Float64, width : Float64, height : Float64) : Harness::Rect
    left, right = span(x, width, self.width, area.width)
    top, bottom = span(y, height, self.height, area.height)
    unless left < right && top < bottom
      raise Failure.new("that region is outside screenshot #{id} (#{self.width}x#{self.height})")
    end
    Harness::Rect.new(area.x + left, area.y + top, right - left, bottom - top)
  end

  # Returns where a range of the picture starts and ends in *logical* units.
  private def span(start : Float64, length : Float64, pixels : Int32, logical : Int32) : {Int32, Int32}
    first = start.clamp(0.0, pixels.to_f)
    last = (start + length).clamp(0.0, pixels.to_f)
    {(first * logical / pixels).floor.to_i, (last * logical / pixels).ceil.to_i}
  end
end

# :nodoc:
# The latest screenshots, so that positions can refer to them.
class Poltergeist::MCP::Shots
  # How many to remember.
  private LIMIT = 100

  @shots = Deque(Shot).new
  @count = 0

  def add(session : String, area : Harness::Rect, width : Int32, height : Int32) : Shot
    @shots.shift if @shots.size == LIMIT
    Shot.new(@count += 1, session, area, width, height).tap { |shot| @shots << shot }
  end

  # Returns screenshot *id* of *session*.
  def get(id : Int32, session : String) : Shot
    @shots.find { |shot| shot.id == id && shot.session == session } ||
      raise Failure.new("session #{session} has no screenshot #{id}; take a new one")
  end

  def forget(session : String) : Nil
    @shots.reject! { |shot| shot.session == session }
  end
end
