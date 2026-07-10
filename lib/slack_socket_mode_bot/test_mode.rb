# frozen_string_literal: true

class SlackSocketModeBot
  # The offline test double exposed as bot.test_mode (bot built with token: "test").
  # It drives the real dispatch without touching the network, and stubs the Web API.
  class TestMode
    def initialize(bot)
      @bot = bot
      @web_api_stubs = {}
      @seq = 0
    end

    # Forget stubs and dedup state. Returns self.
    def reset
      @web_api_stubs.clear
      @bot.instance_variable_get(:@events).clear
      self
    end

    # Stub the Web API response for a method; the block receives the call data.
    def stub_web_api(method, &block)
      @web_api_stubs[method] = block
      self
    end

    # Called in place of the real Web API request; returns the stub's value.
    def call(method, data)
      stub = @web_api_stubs[method]
      return stub.call(data) if stub
      warn "unstubbed Web API call: #{ method }" if $VERBOSE
      { ok: true }
    end

    # Deliver an envelope as if it arrived over the socket; returns the ACK frames.
    def simulate_envelope(envelope)
      envelope = JSON.parse(JSON.generate(envelope), symbolize_names: true)
      envelope[:envelope_id] ||= "test-envelope-#{ @seq += 1 }"
      produced = []
      @bot.send(
        :handle_message,
        "test",
        JSON.generate(envelope),
        send: ->(text) { produced << JSON.parse(text, symbolize_names: true) },
        close: -> {},
      )
      produced
    end
  end
end
