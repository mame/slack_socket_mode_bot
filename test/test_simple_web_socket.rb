require_relative "helper"
require "socket"

# The real SimpleWebSocket over a socketpair, with only the transport constructors stubbed
class SimpleWebSocketTest < Minitest::Test
  SWS = SlackSocketModeBot::SimpleWebSocket

  def setup
    @client, @server = UNIXSocket.pair
    @client.define_singleton_method(:connect) { nil }
    @client.define_singleton_method(:hostname=) { |_| }
    @client.define_singleton_method(:sync_close=) { |_| }
    @events = []
    @ws = build_ws
    # complete the opening handshake
    @ws.step([], [])
    @hs = WebSocket::Handshake::Server.new
    @hs << @server.readpartial(4096)
    @server.write(@hs.to_s)
    @ws.step([], [])
  end

  def teardown
    @client.close rescue nil
    @server.close rescue nil
  end

  # Build a SimpleWebSocket on our socketpair end
  def build_ws
    orig_tcp = TCPSocket.method(:new)
    orig_ssl = OpenSSL::SSL::SSLSocket.method(:new)
    TCPSocket.define_singleton_method(:new) { |*| :unused }
    client = @client
    OpenSSL::SSL::SSLSocket.define_singleton_method(:new) { |*| client }
    SWS.new("wss://slack.invalid/ws") do |*a|
      @events << a
      raise @handler_error if @handler_error && a[0] == :message
    end
  ensure
    TCPSocket.define_singleton_method(:new, orig_tcp)
    OpenSSL::SSL::SSLSocket.define_singleton_method(:new, orig_ssl)
  end

  def server_send(data, type: :text)
    @server.write(WebSocket::Frame::Outgoing::Server.new(version: @hs.version, data: data, type: type).to_s)
  end

  # Read one frame the client sent
  def read_frame
    incoming = WebSocket::Frame::Incoming::Server.new(version: @hs.version)
    incoming << @server.readpartial(4096)
    incoming.next
  end

  def test_handshake_yields_open
    assert_includes @events, [:open]
  end

  def test_incoming_text_message_is_yielded
    server_send('{"hello":1}')
    @ws.step([], [])
    assert_includes @events, [:message, '{"hello":1}', :text]
  end

  def test_outgoing_message_is_framed_on_the_wire
    @ws.send('{"ack":1}')
    @ws.step([], []) # flush the buffered frame
    msg = read_frame
    assert_equal :text, msg.type
    assert_equal '{"ack":1}', msg.data
  end

  def test_ping_is_answered_with_pong
    server_send("hi", type: :ping)
    @ws.step([], []) # read ping -> a pong is buffered
    @ws.step([], []) # flush the pong
    assert_equal :pong, read_frame.type
  end

  def test_close_frame_is_yielded
    server_send("", type: :close)
    @ws.step([], [])
    assert @events.any? { |e| e[0] == :close }
  end

  # A close frame starts closing: the socket is kept open a moment (so the
  # server can close TCP cleanly) instead of being dropped immediately.
  def test_close_frame_starts_closing_without_dropping_yet
    server_send("", type: :close)
    alive = @ws.step([], [])
    assert alive, "the socket is kept open while closing"
    assert @ws.closing?
    refute @client.closed?
  end

  # RFC 6455 §5.5.1: a received close is answered with a close frame.
  def test_close_frame_is_echoed_back
    server_send("", type: :close)
    @ws.step([], [])
    assert_equal :close, read_frame.type
  end

  # RFC 6455 §7.1.1: once the server closes TCP, the closing socket is dropped.
  def test_closing_connection_drops_on_server_eof
    server_send("", type: :close)
    @ws.step([], [])
    assert @ws.closing?
    @server.close
    refute @ws.step([], [])
    assert @client.closed?
  end

  # RFC 6455 §7.1.1: if the server never closes TCP, we drop it after a timeout.
  def test_closing_connection_drops_after_the_close_timeout
    server_send("", type: :close)
    @ws.step([], [])
    assert @ws.closing?
    @ws.instance_variable_set(:@close_deadline, Time.now - 1) # force the close window past
    refute @ws.step([], [])
    assert @client.closed?
  end

  def test_rejects_a_non_secure_scheme
    assert_raises(RuntimeError) { SWS.new("ws://slack.invalid/ws") { } }
  end

  def test_binary_message_is_yielded
    server_send("\x01\x02".b, type: :binary)
    @ws.step([], [])
    assert @events.any? { |e| e[0] == :message && e[2] == :binary }
  end

  # A dead socket (EOF) surfaces as a close and a falsy #step
  def test_eof_yields_close_and_step_returns_false
    @server.close
    alive = @ws.step([], [])
    assert_equal false, alive
    assert @events.any? { |e| e[0] == :close }
  end

  # A peer that closes TCP without a TLS close_notify makes SSL_read raise;
  # that is a dead socket too, not an error to propagate.
  def test_ssl_error_on_read_yields_close_and_step_returns_false
    @client.define_singleton_method(:read_nonblock) do |*|
      raise OpenSSL::SSL::SSLError, "SSL_read: unexpected eof while reading"
    end
    alive = @ws.step([], [])
    assert_equal false, alive
    assert @events.any? { |e| e[0] == :close }
    assert @client.closed?
  end

  def test_socket_error_on_write_yields_close_and_step_returns_false
    @client.define_singleton_method(:write_nonblock) { |*| raise Errno::EPIPE }
    @ws.send("x")
    alive = @ws.step([], [])
    assert_equal false, alive
    assert @events.any? { |e| e[0] == :close }
  end

  # An error from the handler (e.g. its own HTTP call) is not mistaken for
  # this socket dying: it propagates and the connection is left alone.
  def test_handler_error_propagates
    @handler_error = Errno::ECONNRESET
    server_send('{"hello":1}')
    assert_raises(Errno::ECONNRESET) { @ws.step([], []) }
    refute @client.closed?
  end

  def test_close_sends_a_close_frame
    @ws.close
    @ws.step([], []) # flush the buffered close frame
    assert_equal :close, read_frame.type
  end

  # A name resolution failure is retried a few times, then re-raised
  def test_resolution_error_is_retried_then_raised
    attempts = 0
    orig = TCPSocket.method(:new)
    TCPSocket.define_singleton_method(:new) { |*| attempts += 1; raise Socket::ResolutionError, "dns" }
    SWS.define_method(:sleep) { |*| } # don't actually wait between retries
    assert_raises(Socket::ResolutionError) { SWS.new("wss://slack.invalid/ws") { } }
    assert_equal 3, attempts
  ensure
    TCPSocket.define_singleton_method(:new, orig)
    SWS.remove_method(:sleep)
  end
end
