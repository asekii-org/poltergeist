module Poltergeist
  # The clipboard or the primary selection of the session's seat, set and
  # read the way a clipboard manager does.
  #
  # Reading what the program under test copied needs that program to answer
  # while the read waits: pass a block that runs its event loop.
  #
  # ```
  # session.clipboard.text = "pasted"
  # window.clipboard = "copied"
  # session.clipboard.text { window.wait_events(10.milliseconds) } # => "copied"
  # ```
  class Clipboard
    # The MIME types text is offered and looked up in, preferred first.
    TEXT_MIMES = {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"}

    protected def initialize(@control : WlrDataControl | ExtDataControl, @primary : Bool)
    end

    # Offers *text* as the selection's content.
    def text=(text : String) : String
      set(TEXT_MIMES.to_h { |mime| {mime, text.to_slice} })
      text
    end

    # Offers *data*, keyed by MIME type, as the selection's content.
    def set(data : Hash(String, Bytes)) : Nil
      @control.set(@primary, data)
    end

    # Empties the selection.
    def clear : Nil
      @control.set(@primary, nil)
    end

    # Returns the MIME types the selection is offered in; empty when it is
    # empty.
    def mimes : Array(String)
      @control.mimes(@primary, nil)
    end

    # :ditto:
    def mimes(&pump : ->) : Array(String)
      @control.mimes(@primary, pump)
    end

    # Returns the selection as *mime*, or nil when it is not offered in
    # *mime* or its owner does not send it within *timeout*.
    def read(mime : String, timeout : Time::Span = 2.seconds) : Bytes?
      @control.read(@primary, mime, timeout, nil)
    end

    # :ditto:
    def read(mime : String, timeout : Time::Span = 2.seconds, &pump : ->) : Bytes?
      @control.read(@primary, mime, timeout, pump)
    end

    # Returns the selection's text, or nil when it holds none.
    def text(timeout : Time::Span = 2.seconds) : String?
      read_text(timeout, nil)
    end

    # :ditto:
    def text(timeout : Time::Span = 2.seconds, &pump : ->) : String?
      read_text(timeout, pump)
    end

    private def read_text(timeout : Time::Span, pump : Proc(Nil)?) : String?
      mimes = @control.mimes(@primary, pump)
      return unless mime = TEXT_MIMES.find { |candidate| mimes.includes?(candidate) }
      @control.read(@primary, mime, timeout, pump).try { |bytes| String.new(bytes) }
    end
  end

  # The seat's selections through a data-control protocol, on the agent
  # connection; wlr-data-control and ext-data-control are the same protocol
  # under two names.
  private class DataControl(Manager, Device, Source, OfferProxy)
    private class Offer(T)
      getter proxy : T
      getter mimes = [] of String

      def initialize(@proxy : T)
        @proxy.on_event do |opcode, args|
          @mimes << (Wayland.string(args, 0) || "") if opcode == T::ON_OFFER
        end
      end
    end

    @manager : Manager
    @device : Device
    @offers = {} of Void* => Offer(OfferProxy)
    @selection : Offer(OfferProxy)?
    @primary_selection : Offer(OfferProxy)?
    @sources = {} of Bool => Source

    def initialize(@agent : Agent)
      @manager, @device = @agent.lock do
        client = @agent.client
        manager = client.bind(Manager)
        device = manager.get_data_device(client.bind(Wayland::WlSeat))
        device.on_event { |opcode, args| event(opcode, args) }
        {manager, device}
      end
      @agent.sync
    end

    private def event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Device::ON_DATA_OFFER
        @offers[args[0].o] = Offer(OfferProxy).new(OfferProxy.new(args[0].o))
      when Device::ON_SELECTION
        @selection = adopt(args[0].o, @selection)
      when Device::ON_PRIMARY_SELECTION
        @primary_selection = adopt(args[0].o, @primary_selection)
      end
    end

    private def adopt(pointer : Void*, old : Offer(OfferProxy)?) : Offer(OfferProxy)?
      old.try &.proxy.destroy
      @offers.delete(pointer) unless pointer.null?
    end

    def set(primary : Bool, data : Hash(String, Bytes)?) : Nil
      @agent.lock do
        source = data.try { |content| source(primary, content) }
        primary ? @device.set_primary_selection(source) : @device.set_selection(source)
      end
      @agent.sync
    end

    private def source(primary : Bool, data : Hash(String, Bytes)) : Source
      source = @manager.create_data_source
      data.each_key { |mime| source.offer(mime) }
      source.on_event do |opcode, args|
        case opcode
        when Source::ON_SEND
          fd = args[1].h
          if bytes = data[Wayland.string(args, 0) || ""]?
            Fd.send(fd, bytes)
          else
            LibC.close(fd)
          end
        when Source::ON_CANCELLED
          @sources.delete(primary) if @sources[primary]?.same?(source)
          source.destroy
        end
      end
      @sources[primary] = source
    end

    def mimes(primary : Bool, pump : Proc(Nil)?) : Array(String)
      update(pump)
      @agent.lock { offer(primary).try(&.mimes.dup) || [] of String }
    end

    def read(primary : Bool, mime : String, timeout : Time::Span, pump : Proc(Nil)?) : Bytes?
      update(pump)
      @agent.receive(timeout, pump) do |write|
        offer = offer(primary)
        next false unless offer && offer.mimes.includes?(mime)
        offer.proxy.receive(mime, write)
        true
      end
    end

    private def offer(primary : Bool) : Offer(OfferProxy)?
      primary ? @primary_selection : @selection
    end

    # Lets the program under test send what it queued, then takes the
    # selection events the compositor sent so far.
    private def update(pump : Proc(Nil)?) : Nil
      pump.try &.call
      @agent.sync(pump: pump)
    end
  end

  private alias WlrDataControl = DataControl(Wayland::ZwlrDataControlManagerV1, Wayland::ZwlrDataControlDeviceV1,
                                             Wayland::ZwlrDataControlSourceV1, Wayland::ZwlrDataControlOfferV1)
  private alias ExtDataControl = DataControl(Wayland::ExtDataControlManagerV1, Wayland::ExtDataControlDeviceV1,
                                             Wayland::ExtDataControlSourceV1, Wayland::ExtDataControlOfferV1)
end
