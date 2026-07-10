# Offline tests for echo_bot.rb. Run with: ruby examples/test_echo_bot.rb
#
# token: "test" builds an offline bot (no connection), and echo_bot.rb skips
# #run for it, so requiring the script just gives us $bot to drive.
ENV["SLACK_BOT_TOKEN"] = "test"
ENV["SLACK_APP_TOKEN"] = "test"

require_relative "echo_bot"
require "minitest/autorun"

class EchoBotTest < Minitest::Test
  def setup
    $bot.test_mode.reset
    @posted = []
    $bot.test_mode.stub_web_api("chat.postMessage") {|data| @posted << data; { ok: true } }
  end

  def events_api(event)
    { type: "events_api", payload: { event: event } }
  end

  def test_echoes_an_app_mention_back_to_its_channel
    $bot.test_mode.simulate_envelope(events_api(type: "app_mention", text: "hello", channel: "C123"))
    assert_equal [{ channel: "C123", text: "echo:hello" }], @posted
  end

  def test_ignores_events_that_are_not_app_mentions
    $bot.test_mode.simulate_envelope(events_api(type: "reaction_added"))
    assert_empty @posted
  end
end
