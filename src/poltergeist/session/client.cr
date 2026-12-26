module Poltergeist
  # A connection to the compositor and the globals it announces.
  private class Client
    @connection : Wayland::Connection
    @globals : Wayland::GlobalList
    @queue : Wayland::EventQueue(Client)
    @closed = false

    def initialize(name : String)
      @connection = Client.connect(name)
      @globals, @queue = Wayland.registry_queue_init(Client, @connection)
    end

    protected def self.connect(name : String) : Wayland::Connection
      path = name.starts_with?('/') ? name : File.join(ENV["XDG_RUNTIME_DIR"]? || "", name)
      Wayland::Connection.from_socket(UNIXSocket.new(path))
    rescue error : IO::Error | ArgumentError | Wayland::Error
      raise Error.new("cannot connect to Wayland display #{name}")
    end

    # Binds the global of *type*, at the highest version both sides know.
    def bind(type : T.class) : T forall T
      global = globals(type).first? || raise Error.new("the compositor has no #{type.interface.name}")
      @globals.registry.bind(type, global.name, version(type, global), Wayland::NoopData.new)
    end

    # Binds every global of *type*, as one per screen for outputs. The block
    # receives their events, with the position of the global in the result.
    def bind_all(type : T.class, &handler : Int32, Wayland::Event ->) : Array(T) forall T
      globals(type).map_with_index do |global, index|
        @globals.registry.bind(type, global.name, version(type, global), queue) do |_, _, event, _, _, _|
          handler.call(index, event)
        end
      end
    end

    # Returns the queue that event handlers are attached to.
    def queue : Wayland::QueueHandle(Client)
      @queue.handle
    end

    def display : Wayland::Protocol::WlDisplay
      @connection.display
    end

    # Sends what is queued and waits until the compositor handled it.
    def roundtrip : Nil
      raise Error.new("the Wayland connection is closed") if @closed
      begin
        @queue.roundtrip(self)
      rescue error : Wayland::Error
        raise Error.new("the compositor closed the connection (#{error.message})")
      end
    end

    # Starts reading events; returns nil while there are some to dispatch.
    def prepare_read : Wayland::ReadEventsGuard?
      @connection.prepare_read
    end

    # Runs the handlers of the events read so far.
    def dispatch : Nil
      @queue.dispatch_pending(self)
    end

    def fd : Int32
      @connection.poll_fd
    end

    # Sends what is queued. A lost connection shows on the next read.
    def flush : Nil
      @connection.flush
    rescue Wayland::Error
    end

    def has?(type : T.class) : Bool forall T
      !globals(type).empty?
    end

    def close : Nil
      return if @closed
      @closed = true
      @connection.close
    end

    private def globals(type : T.class) : Array(Wayland::Global) forall T
      @globals.contents.clone_list.select { |global| global.interface == type.interface.name }
    end

    private def version(type : T.class, global : Wayland::Global) : UInt32 forall T
      Math.min(global.version, type.interface.version)
    end
  end
end
