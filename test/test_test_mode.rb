require "minitest/autorun"
require "slack_socket_mode_bot"

# The user-facing test mode (bot.test_mode, built with token: "test").
class TestModeTest < Minitest::Test
  def build(&block)
    SlackSocketModeBot.new(token: "test", app_token: block && "test", &block)
  end

  # A minimal Events API envelope wrapping one event.
  def events_api(event, **extra)
    { type: "events_api", payload: { event: event, **extra } }
  end

  def test_runs_the_handler_and_stubs_web_api_calls
    posted = nil
    bot = build do |json|
      ev = json[:payload][:event]
      bot.call("chat.postMessage", { channel: ev[:channel], text: ev[:text].upcase })
    end
    bot.test_mode.stub_web_api("chat.postMessage") {|data| posted = data; { ok: true } }

    bot.test_mode.simulate_envelope(events_api({ type: "message", text: "hi", channel: "C1" }))

    assert_equal "C1", posted[:channel]
    assert_equal "HI", posted[:text]
  end

  def test_acks_every_delivery
    bot = build {|_json| nil }
    frames = bot.test_mode.simulate_envelope(events_api({ type: "message", text: "x", channel: "C1" }))
    assert_equal 1, frames.size
    refute_nil frames.first[:envelope_id]
  end

  def test_block_form_registers_the_handler
    seen = []
    bot = build {|json| seen << json[:type] }
    bot.test_mode.simulate_envelope(events_api({ type: "message" }))
    assert_equal ["events_api"], seen
  end

  def test_slash_command_return_value_becomes_the_response_payload
    bot = build {|_json| { text: "pong" } }
    frames = bot.test_mode.simulate_envelope(type: "slash_commands", accepts_response_payload: true, payload: { command: "/ping" })
    assert_equal({ text: "pong" }, frames.first[:payload])
  end

  def test_events_api_does_not_carry_a_response_payload
    bot = build {|_json| { text: "ignored" } }
    frames = bot.test_mode.simulate_envelope(events_api({ type: "message" }))
    assert_nil frames.first[:payload]
  end

  def test_duplicate_event_ids_run_the_handler_once_but_ack_twice
    calls = 0
    bot = build {|_json| calls += 1 }
    f1 = bot.test_mode.simulate_envelope(events_api({ type: "message" }, event_id: "Ev1", event_time: Time.now.to_i))
    f2 = bot.test_mode.simulate_envelope(events_api({ type: "message" }, event_id: "Ev1", event_time: Time.now.to_i))
    assert_equal 1, calls, "the duplicate must not reach the handler"
    assert_equal 1, f1.size
    assert_equal 1, f2.size, "but both must be ACKed so Slack stops resending"
  end

  def test_distinct_deliveries_are_not_deduplicated
    calls = 0
    bot = build {|_json| calls += 1 }
    bot.test_mode.simulate_envelope(events_api({ type: "message" }))
    bot.test_mode.simulate_envelope(events_api({ type: "message" }))
    assert_equal 2, calls
  end

  def test_stub_web_api_block_sees_the_call_data_and_sets_the_response
    seen = nil
    bot = build
    bot.test_mode.stub_web_api("auth.test") {|data| seen = data; { ok: true, user_id: "U42" } }
    assert_equal({ ok: true, user_id: "U42" }, bot.call("auth.test", { note: "hi" }))
    assert_equal({ note: "hi" }, seen)
  end

  def test_call_defaults_to_ok_true_when_unstubbed
    assert_equal({ ok: true }, build.call("chat.postMessage", {}))
  end

  def test_opens_no_connections
    bot = build
    assert_empty bot.instance_variable_get(:@conns)
    assert bot.test_mode?
    refute_nil bot.test_mode
  end

  def test_a_production_bot_has_no_test_mode
    bot = SlackSocketModeBot.new(token: "xoxb")
    refute bot.test_mode?
    assert_nil bot.test_mode
  end

  def test_run_and_step_fail_loud_in_test_mode
    bot = build
    assert_raises(SlackSocketModeBot::Error) { bot.run }
    assert_raises(SlackSocketModeBot::Error) { bot.step }
  end

  def test_reset_clears_stubs
    bot = build
    bot.test_mode.stub_web_api("x") { { ok: false } }
    bot.test_mode.reset
    assert_equal({ ok: true }, bot.call("x", {}), "the stub was cleared")
  end

  def test_string_keyed_envelopes_are_accepted
    types = []
    bot = build {|json| types << json[:type] }
    bot.test_mode.simulate_envelope("type" => "events_api", "payload" => { "event" => { "type" => "message" } })
    assert_equal ["events_api"], types
  end
end
