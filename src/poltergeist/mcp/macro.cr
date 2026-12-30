require "file_utils"
require "json"
require "yaml"
require "./tool"

# :nodoc:
# A recorded task: steps that are tool calls, replayed without a model.
class Poltergeist::MCP::Macro
  alias Arguments = Hash(String, JSON::Any)

  # A tool, or an action of `input`, and its arguments.
  record Step, name : String, args : Arguments do
    # Returns the step in one line.
    def describe : String
      line = String.build do |io|
        io << name
        args.each { |key, value| io << ' ' << key << '=' << (value.as_s? || value.to_json) }
      end
      line = line.gsub(/\s+/, ' ')
      line.size > 160 ? "#{line[0, 159]}…" : line
    end
  end

  # Where macros are kept.
  enum Scope
    Project
    User
  end

  private NAME = /\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/
  # What a value may be called.
  VALUE = /\A[A-Za-z_][A-Za-z0-9_]*\z/

  private KEYS = {"description", "session", "values", "steps"}

  getter name : String
  getter description : String
  # The arguments of `session_open`, and `scale`.
  getter session : Arguments
  # The values steps name as `{{name}}` with their defaults; nil for one
  # that has to be given, such as a password.
  getter values : Hash(String, String?)
  getter steps : Array(Step)

  def initialize(@name, @description, @session, @values, @steps)
    raise Failure.new("macro names are letters, digits, `_`, `.` and `-`, not #{name.inspect}") unless name.matches?(NAME)
    values.each_key { |key| raise Failure.new("#{key.inspect} is no name for a value") unless key.matches?(VALUE) }
  end

  def live? : Bool
    session["mode"]?.try(&.as_s?) == "live"
  end

  # Returns the folder of *scope*.
  def self.folder(scope : Scope) : String
    case scope
    in Scope::User
      config = ENV["XDG_CONFIG_HOME"]?.presence || Path.home.join(".config").to_s
      File.join(config, "poltergeist", "macros")
    in Scope::Project
      File.join(project, ".poltergeist", "macros")
    end
  end

  # Returns the nearest folder above the working one that is a repository or
  # has macros, else the working one.
  private def self.project : String
    here = Path[Dir.current]
    ([here] + here.parents.reverse).each do |path|
      break if path == Path.home
      return path.to_s if File.exists?(path / ".git") || Dir.exists?(path / ".poltergeist")
    end
    here.to_s
  end

  # Returns the file of every macro, those of the project before the user's.
  def self.files : Array(String)
    Scope.values.flat_map { |scope| Dir.glob(File.join(folder(scope), "*.yml")).sort }.uniq
  end

  # Returns the macro *given* names: by a path when it has a `/` or ends in
  # `.yml`, else by name.
  def self.find(given : String) : Macro
    return read(given) if given.includes?('/') || given.ends_with?(".yml")
    path = files.find { |file| File.basename(file, ".yml") == given }
    read(path || raise Failure.new("no macro #{given.inspect}; there are: #{files.map { |file| File.basename(file, ".yml") }.join(", ").presence || "none"}"))
  end

  # Reads the macro file *path*.
  def self.read(path : String) : Macro
    root = json(YAML::Nodes.parse(File.read(path)).nodes.first?).as_h? || raise Failure.new("#{path}: a macro is a mapping")
    root.each_key { |key| raise Failure.new("#{path}: unknown key #{key}; there are #{KEYS.join(", ")}") unless KEYS.includes?(key) }
    values = {} of String => String?
    root["values"]?.try(&.as_h?).try(&.each { |key, value| values[key] = value.raw.try(&.to_s) })
    steps = (root["steps"]?.try(&.as_a?) || raise Failure.new("#{path}: no steps")).map_with_index(1) do |any, index|
      pair = any.as_h?
      raise Failure.new("#{path}: step #{index} is not one action with its arguments") unless pair && pair.size == 1
      Step.new(pair.first_key, arguments(pair.first_value, "#{path}: step #{index}"))
    end
    session = root["session"]?.try { |any| arguments(any, "#{path}: session") } || Arguments.new
    new(File.basename(path, ".yml"), root["description"]?.try(&.as_s?) || "", session, values, steps)
  rescue ex : File::Error
    raise Failure.new("cannot read #{path}: #{ex.message}")
  rescue ex : YAML::ParseException
    raise Failure.new("#{path}: #{ex.message}")
  end

  private def self.arguments(any : JSON::Any, subject : String) : Arguments
    return Arguments.new if any.raw.nil?
    any.as_h? || raise Failure.new("#{subject}: the arguments must be a mapping")
  end

  # Returns the value of *node*. Only `true` and `false` are booleans: YAML
  # also takes `on` and `yes` for one, which are an argument and a button.
  private def self.json(node : YAML::Nodes::Node?) : JSON::Any
    case node
    when YAML::Nodes::Mapping
      found = Arguments.new
      node.each { |key, value| found[key.as(YAML::Nodes::Scalar).value] = json(value) }
      JSON::Any.new(found)
    when YAML::Nodes::Sequence
      JSON::Any.new(node.nodes.map { |each| json(each) })
    when YAML::Nodes::Scalar
      case raw = YAML::Schema::Core.parse_scalar(node)
      when Int64, Float64, Nil then JSON::Any.new(raw)
      when Bool                then JSON::Any.new(node.value.downcase.in?("true", "false") ? raw : node.value)
      else                          JSON::Any.new(node.value)
      end
    else
      JSON::Any.new(nil)
    end
  end

  # Writes the macro to its file in *scope* and returns the path.
  def write(scope : Scope, overwrite : Bool = false) : String
    folder = Macro.folder(scope)
    path = File.join(folder, "#{name}.yml")
    raise Failure.new("#{path} exists; pass overwrite: true to replace it") if File.exists?(path) && !overwrite
    Dir.mkdir_p(folder)
    File.write(path, to_yaml)
    path
  rescue ex : File::Error
    raise Failure.new("cannot write #{path}: #{ex.message}")
  end

  def to_yaml(yaml : YAML::Nodes::Builder) : Nil
    yaml.mapping do
      unless description.empty?
        yaml.scalar "description"
        description.to_yaml(yaml)
      end
      yaml.scalar "session"
      flow(session, yaml)
      unless values.empty?
        yaml.scalar "values"
        values.to_yaml(yaml)
      end
      yaml.scalar "steps"
      yaml.sequence do
        steps.each do |step|
          yaml.mapping do
            yaml.scalar step.name
            flow(step.args, yaml)
          end
        end
      end
    end
  end

  # Writes *args* on one line, except for the steps of an `input`.
  private def flow(args : Arguments, yaml : YAML::Nodes::Builder) : Nil
    style = args.has_key?("steps") ? YAML::MappingStyle::BLOCK : YAML::MappingStyle::FLOW
    yaml.mapping(style: style) do
      args.each do |key, value|
        yaml.scalar key
        if (list = value.as_a?) && key == "steps"
          yaml.sequence { list.each { |each| flow(each.as_h, yaml) } }
        else
          plain(value, yaml)
        end
      end
    end
  end

  private def plain(value : JSON::Any, yaml : YAML::Nodes::Builder) : Nil
    case raw = value.raw
    when Array
      yaml.sequence(style: YAML::SequenceStyle::FLOW) { raw.each { |each| plain(each, yaml) } }
    when Hash
      flow(raw, yaml)
    else
      raw.to_yaml(yaml)
    end
  end

  # Returns the values to replay with: *given* over the defaults. The block
  # returns one that is missing, or nil.
  def fill(given : Hash(String, String), & : String -> String?) : Hash(String, String)
    given.each_key do |key|
      raise Failure.new("#{name} has no value #{key}; it takes #{values.keys.join(", ").presence || "none"}") unless values.has_key?(key)
    end
    values.to_h do |key, default|
      {key, given[key]? || default || yield(key) || raise Failure.new("#{name} needs a value for #{key}")}
    end
  end

  # Returns *args* with `{{name}}` replaced by the values in *filled*.
  def self.insert(args : Arguments, filled : Hash(String, String)) : Arguments
    replace(args) { |text| text.gsub(/\{\{(\w+)\}\}/) { |whole| filled[$1]? || whole } }
  end

  # Returns *args* with every string in it changed by the block.
  def self.replace(args : Arguments, &block : String -> String) : Arguments
    args.transform_values { |value| replace(value, &block) }
  end

  private def self.replace(value : JSON::Any, &block : String -> String) : JSON::Any
    case raw = value.raw
    when String then JSON::Any.new(block.call(raw))
    when Array  then JSON::Any.new(raw.map { |each| replace(each, &block) })
    when Hash   then JSON::Any.new(raw.transform_values { |each| replace(each, &block) })
    else             value
    end
  end
end
