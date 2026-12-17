class SlackSocketModeBot::SimpleWebSocket
  # Seconds to wait for the server's TCP close before dropping the socket ourselves.
  CLOSE_TIMEOUT = 10

  def initialize(url)
    uri = URI.parse(url)

    unless uri.scheme == "https" || uri.scheme == "wss"
      raise "unexpected scheme (not secure?): #{ uri.scheme }"
    end

    ctx = OpenSSL::SSL::SSLContext.new
    ctx.verify_mode = OpenSSL::SSL::VERIFY_PEER
    ctx.verify_hostname = true
    ctx.cert_store = OpenSSL::X509::Store.new
    ctx.cert_store.set_default_paths

    count = 0
    begin
      io = TCPSocket.new(uri.host, uri.port || 443)
      @io = OpenSSL::SSL::SSLSocket.new(io, ctx)
      @io.sync_close = true
      @io.hostname = uri.host
      @io.connect
    rescue Socket::ResolutionError
      sleep 1
      count += 1
      retry if count < 3
      raise
    end

    @version = nil
    @close_deadline = nil # nil while open; a Time once closing

    @fib = Fiber.new do
      begin
        handshake = WebSocket::Handshake::Client.new(url: url)
        @write_buff = handshake.to_s.dup
        handshake << Fiber.yield until handshake.finished?

        @version = handshake.version
        yield :open

        frame = WebSocket::Frame::Incoming::Client.new
        frame << handshake.leftovers
        while true
          while msg = frame.next
            case msg.type
            when :close
              was_closing = closing?
              close
              yield :close unless was_closing
            when :ping
              send(msg.data, type: :pong)
            when :pong
            when :text
              yield :message, msg.data, :text
            when :binary
              yield :message, msg.data, :binary
            end
          end
          frame << Fiber.yield
        end
      rescue EOFError
      ensure
        yield :close unless closing?
      end
    end

    @fib.resume
  end

  def closing? = !@close_deadline.nil?

  def send(data, type: :text, code: nil)
    raise "not opened yet" unless @version
    frame = WebSocket::Frame::Outgoing::Client.new(version: @version, data: data, type: type, code: code)
    @write_buff << frame.to_s
  end

  def close(code: 1000, reason: "")
    return if closing? || @io.closed?
    send(reason, type: :close, code: code)
    @close_deadline = Time.now + CLOSE_TIMEOUT
  end

  def step(read_ios, write_ios)
    if @close_deadline && Time.now >= @close_deadline
      @io.close unless @io.closed?
      return false
    end

    wait_readable = wait_writable = false

    while true
      read_buff = io_or_lost { @io.read_nonblock(4096, exception: false) }
      case read_buff
      when :wait_readable then wait_readable = true; break
      when :wait_writable then wait_writable = true; break
      when nil, :lost
        return lost
      else
        @fib.resume(read_buff)
      end
    end

    unless @write_buff.empty?
      len = io_or_lost { @io.write_nonblock(@write_buff, exception: false) }
      case len
      when :wait_readable then wait_readable = true
      when :wait_writable then wait_writable = true
      when :lost then return lost
      else
        @write_buff.clear
      end
    end

    read_ios << @io if wait_readable
    write_ios << @io if wait_writable
    return true
  end

  # SSLError: a peer that closes TCP without a TLS close_notify.
  private def io_or_lost
    yield
  rescue SystemCallError, OpenSSL::SSL::SSLError
    :lost
  end

  private def lost
    begin
      @fib.raise(EOFError)
    rescue FiberError
    end
    @io.close unless @io.closed?
    false
  end
end
