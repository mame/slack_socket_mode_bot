# frozen_string_literal: true

require "uri"
require "net/http"
require "openssl"
require "websocket"
require "json"

require_relative "slack_socket_mode_bot/version"
require_relative "slack_socket_mode_bot/simple_web_socket"

class SlackSocketModeBot
  class Error < StandardError; end

  API_BASE = "https://slack.com/api/"

  # Internal signal: retry after `wait` seconds. Always caught in #call.
  class Retry < StandardError
    attr_reader :wait
    def initialize(wait)
      @wait = wait
      super("retry after #{ wait }s")
    end
  end
  private_constant :Retry

  # Max seconds to sleep on a 429 Retry-After; #call may run in the event loop.
  RETRY_AFTER_CAP = 60

  # #run wakes at least this often so an empty watch set never blocks forever.
  SELECT_TIMEOUT = 30

  #: (token: String, ?app_token: String, ?num_of_connections: Integer, ?debug: boolean, ?logger: Logger) { (untyped) -> untyped } -> void
  def initialize(token:, app_token: nil, num_of_connections: 4, debug: false, logger: nil, &callback)
    @token = token
    @app_token = app_token
    @conns = []
    @debug = debug
    @logger = logger
    @events = {}
    @callback = callback
    @test_mode = nil
    if token == "test"
      # Offline test double; #call is stubbed and dispatch is driven without connecting.
      require_relative "slack_socket_mode_bot/test_mode"
      @test_mode = TestMode.new(self)
    end
    # app_token and the handler come as a pair, else the bot hangs or crashes on the first event.
    raise ArgumentError, "app_token is required on Socket Mode" if callback && !app_token
    raise ArgumentError, "block is required on Socket Mode" if app_token && !callback
    # No app token: Web API calls only, no Socket Mode connections.
    @num_of_connections = app_token ? num_of_connections : 0
    replenish_connections unless test_mode?
  end

  # The offline test double when built with token: "test", otherwise nil.
  attr_reader :test_mode

  #: -> bool
  def test_mode?
    !!@test_mode
  end

  #: (String method, untyped data, ?token: String) -> untyped
  def call(method, data, token: @token)
    return @test_mode.call(method, data) if @test_mode

    url = URI(API_BASE + method)
    body = JSON.generate(data)
    headers = {
      "Content-type" => "application/json; charset=utf-8",
      "Authorization" => "Bearer " + token,
    }

    retries = 0
    begin
      res = Net::HTTP.post(url, body, headers)

      case res
      when Net::HTTPSuccess
        json = JSON.parse(res.body, symbolize_names: true)
        raise Error, json[:error] unless json[:ok]
        json
      when Net::HTTPTooManyRequests
        # Rejected, not processed: safe to retry after Retry-After seconds.
        raise Retry, Integer(res["retry-after"] || retries + 1)
      else
        # 5xx etc.: may already be processed, so don't retry; just don't crash.
        raise Error, "HTTP #{ res.code } #{ res.message }"
      end
    rescue Socket::ResolutionError, Net::OpenTimeout
      # Never sent (DNS / connect failure): safe to retry.
      retries += 1
      raise if retries >= 3
      sleep 1
      retry
    rescue Retry => e
      # Don't block the event loop on an absurdly long wait.
      retries += 1
      raise Error, "rate limited (retry-after: #{ e.wait }s)" if retries >= 3 || e.wait > RETRY_AFTER_CAP
      sleep e.wait
      retry
    end
  end

  private def replenish_connections
    while @conns.count {|ws| !ws.closing? } < @num_of_connections
      begin
        add_connection
      rescue => e
        @logger.warn("[reconnect] failed: #{ e.message }") if @logger
        break
      end
    end
    # Fail loud rather than degrade silently once every connection is gone.
    raise Error, "all socket connections lost" if @num_of_connections > 0 && @conns.empty?
  end

  private def add_connection
    json = call("apps.connections.open", {}, token: @app_token)

    url = json[:url]
    url += "&debug_reconnects=true" if @debug
    ws = SimpleWebSocket.new(url) do |type, data|
      case type
      when :open
        @logger.info("[ws:#{ ws.object_id }] websocket open") if @logger
      when :close
        # #step drops the dead connection; #replenish_connections reopens it.
        @logger.info("[ws:#{ ws.object_id }] websocket closed") if @logger
      when :message
        # `send` delivers a reply frame; `close` tears the socket down.
        handle_message(ws.object_id, data, send: ->(text) { ws.send(text) }, close: -> { ws.close })
      end
    end

    @conns << ws
  end

  # Dispatch one frame (log, dedup, run callback, ACK); send/close are injected so tests can drive it.
  private def handle_message(id, data, send:, close:)
    begin
      json = JSON.parse(data, symbolize_names: true)
    rescue JSON::ParserError
      # A stray non-JSON frame: skip it, don't open a spurious connection.
      @logger.warn("[ws:#{ id }] received a non-JSON message; ignored") if @logger
      return
    end

    @logger.debug("[ws:#{ id }] slack message: #{ JSON.generate(json) }") if @logger

    case json[:type]
    when "hello"
      @logger.info("[ws:#{ id }] hello (active connections: #{ @conns.size })") if @logger
    when "disconnect"
      close.call
      @logger.info("[ws:#{ id }] disconnect (active connections: #{ @conns.size })") if @logger
    else
      payload = json[:payload]
      if @logger
        # Log a per-type identifier; event_id/retry only apply to events_api.
        detail =
          case json[:type]
          when "events_api"   then [payload.dig(:event, :type), payload[:event_id]].compact.join(" ")
          when "slash_commands" then payload[:command]
          else payload[:type]
          end
        retry_n = json[:retry_attempt].to_i
        line = "[ws:#{ id }] #{ json[:type] }"
        line += " #{ detail }" if detail && !detail.empty?
        line += " (retry ##{ retry_n })" if retry_n > 0
        @logger.info(line)
      end
      # Only events_api has an event_id; dedup just those (others have none).
      event_id = payload[:event_id]
      expired = Time.now.to_i - 600
      @events.reject! {|_, timestamp| timestamp < expired }

      # ACK every message; only skip the handler for a duplicate, else Slack resends.
      duplicate = event_id && @events[event_id]
      @events[event_id] = payload[:event_time] if event_id

      response = { envelope_id: json[:envelope_id] }
      unless duplicate
        result = @callback.call(json)
        response[:payload] = result if json[:accepts_response_payload]
      end
      send.call(JSON.generate(response))
    end
  end

  #: -> [Array[IO], Array[IO]]
  def step
    raise Error, "not supported in test mode" if @test_mode
    read_ios, write_ios = [], []
    # Step new connections in this pass too, or their handshake waits SELECT_TIMEOUT.
    i = 0
    (@conns.size + @num_of_connections).times do
      if i == @conns.size
        # A closing connection is kept until it closes but no longer counts.
        break if @conns.count {|ws| !ws.closing? } >= @num_of_connections
        begin
          add_connection
        rescue => e
          @logger.warn("[reconnect] failed: #{ e.message }") if @logger
          # Fail loud rather than degrade silently once every connection is gone.
          raise Error, "all socket connections lost" if @conns.empty?
          break
        end
      end
      if @conns[i].step(read_ios, write_ios)
        i += 1
      else
        @conns.delete_at(i)
      end
    end
    return read_ios, write_ios
  end

  #: -> bot
  def run
    while true
      read_ios, write_ios = step
      IO.select(read_ios, write_ios, nil, SELECT_TIMEOUT)
    end
  end
end
