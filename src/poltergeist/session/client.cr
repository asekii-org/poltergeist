module Poltergeist
  # A connection to the compositor and the globals it announces.
  private class Client
    @globals = Hash(String, Array({UInt32, UInt32})).new { |hash, key| hash[key] = [] of {UInt32, UInt32} }
    @closed = false

    def initialize(name : String)
      @display = Wayland::LibWayland.wl_display_connect(name)
      raise Error.new("cannot connect to Wayland display #{name}") if @display.null?
      @registry = Wayland::WlDisplay.new(@display).get_registry
      @registry.on_event do |opcode, args|
        if opcode == Wayland::WlRegistry::ON_GLOBAL
          @globals[Wayland.string(args, 1) || ""] << {args[0].u, args[2].u}
        end
      end
      roundtrip
    end

    # Binds the global of *type*, at the highest version both sides know.
    def bind(type : T.class) : T forall T
      name, version = @globals[T::NAME]?.try(&.first?) || raise Error.new("the compositor has no #{T::NAME}")
      @registry.bind(name, type, Math.min(version, T::VERSION))
    end

    # Binds every global of *type*, as one per screen for outputs.
    def bind_all(type : T.class) : Array(T) forall T
      (@globals[T::NAME]? || [] of {UInt32, UInt32}).map do |name, version|
        @registry.bind(name, type, Math.min(version, T::VERSION))
      end
    end

    # Sends what is queued and waits until the compositor handled it.
    def roundtrip : Nil
      raise Error.new("the Wayland connection is closed") if @closed
      if Wayland::LibWayland.wl_display_roundtrip(@display) < 0
        raise Error.new("the compositor closed the connection (error #{Wayland::LibWayland.wl_display_get_error(@display)})")
      end
      Wayland.raise_pending
    end

    # Returns the libwayland display.
    def to_unsafe : Void*
      @display
    end

    def fd : Int32
      Wayland::LibWayland.wl_display_get_fd(@display)
    end

    def flush : Nil
      Wayland::LibWayland.wl_display_flush(@display)
    end

    def has?(type : T.class) : Bool forall T
      !!@globals[T::NAME]?.try(&.present?)
    end

    def close : Nil
      return if @closed
      @closed = true
      Wayland::LibWayland.wl_display_disconnect(@display)
    end
  end
end
