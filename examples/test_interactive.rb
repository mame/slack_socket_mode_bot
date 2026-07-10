# Offline tests for interactive.rb. Run with: ruby examples/test_interactive.rb
ENV["SLACK_BOT_TOKEN"] = "test"
ENV["SLACK_APP_TOKEN"] = "test"

require_relative "interactive"
require "minitest/autorun"

class InteractiveTest < Minitest::Test
  def setup
    $bot.test_mode.reset
    @posted = []
    $bot.test_mode.stub_web_api("chat.postMessage") {|data| @posted << data; { ok: true } }
  end

  def test_app_mention_replies_with_a_button
    $bot.test_mode.simulate_envelope(
      type: "events_api",
      payload: { event: { type: "app_mention", channel: "C1" } },
    )

    button = @posted.last[:blocks].first[:elements].first
    assert_equal "C1", @posted.last[:channel]
    assert_equal "button", button[:type]
    assert_equal "click_me", button[:action_id]
  end

  def test_clicking_the_button_posts_a_reply
    $bot.test_mode.simulate_envelope(
      type: "interactive",
      payload: {
        type: "block_actions",
        channel: { id: "C1" },
        actions: [{ action_id: "click_me" }],
      },
    )

    assert_equal "C1", @posted.last[:channel]
    assert_equal "You clicked the button!", @posted.last[:text]
  end
end
