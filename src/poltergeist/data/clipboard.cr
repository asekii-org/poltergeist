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
      property! proxy : T
      getter mimes = [] of String
    end

    @manager : Manager
    @device : Device
    # Offers whose announcement is still queued, oldest first.
    @announced = Deque(Offer(OfferProxy)).new
    @offers = [] of Offer(OfferProxy)
    @selection : Offer(OfferProxy)?
    @primary_selection : Offer(OfferProxy)?
    @sources = {} of Bool => Source

    def initialize(@agent : Agent)
      @manager, @device = @agent.lock do
        client = @agent.client
        manager = client.bind(Manager)
        announce = ->(_opcode : UInt16, queue : Wayland::QueueHandle(Client)) { announce(queue) }
        device = manager.get_data_device(client.bind(Wayland::Protocol::WlSeat), client.queue,
          child_factory: announce) { |_, _, event| handle(event) }
        {manager, device}
      end
      @agent.sync
    end

    # Returns the handler of an offer the compositor is about to announce.
    private def announce(queue : Wayland::QueueHandle(Client)) : Wayland::ObjectData
      offer = Offer(OfferProxy).new
      @announced << offer
      queue.make_data(OfferProxy, OfferProxy::Event, nil) do |_, _, event|
        offer.mimes << event.mime_type if event.is_a?(OfferProxy::Event::Offer)
      end.as(Wayland::ObjectData)
    end

    private def handle(event : Device::Event) : Nil
      case event
      when Device::Event::DataOffer
        offer = @announced.shift
        offer.proxy = event.id
        @offers << offer
      when Device::Event::Selection
        @selection = adopt(event.id, @selection)
      when Device::Event::PrimarySelection
        @primary_selection = adopt(event.id, @primary_selection)
      end
    end

    private def adopt(proxy : OfferProxy?, old : Offer(OfferProxy)?) : Offer(OfferProxy)?
      old.try &.proxy.destroy
      return unless proxy
      @offers.index(&.proxy.==(proxy)).try { |index| @offers.delete_at(index) }
    end

    def set(primary : Bool, data : Hash(String, Bytes)?) : Nil
      @agent.lock do
        source = data.try { |content| source(primary, content) }
        primary ? @device.set_primary_selection(source) : @device.set_selection(source)
      end
      @agent.sync
    end

    private def source(primary : Bool, data : Hash(String, Bytes)) : Source
      source = @manager.create_data_source(@agent.client.queue) do |_, proxy, event|
        case event
        when Source::Event::Send
          Fd.answer(event.fd, data[event.mime_type]?)
        when Source::Event::Cancelled
          @sources.delete(primary) if @sources[primary]? == proxy
          proxy.destroy
        end
      end
      data.each_key { |mime| source.offer(mime) }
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

  private alias WlrDataControl = DataControl(
    Wayland::Protocol::ZwlrDataControlManagerV1, Wayland::Protocol::ZwlrDataControlDeviceV1,
    Wayland::Protocol::ZwlrDataControlSourceV1, Wayland::Protocol::ZwlrDataControlOfferV1,
  )
  private alias ExtDataControl = DataControl(
    Wayland::Protocol::ExtDataControlManagerV1, Wayland::Protocol::ExtDataControlDeviceV1,
    Wayland::Protocol::ExtDataControlSourceV1, Wayland::Protocol::ExtDataControlOfferV1,
  )
end
