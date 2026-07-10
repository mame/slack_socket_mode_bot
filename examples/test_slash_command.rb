# Offline tests for slash_command.rb. Run with: ruby examples/test_slash_command.rb
ENV["SLACK_BOT_TOKEN"] = "test"
ENV["SLACK_APP_TOKEN"] = "test"

require_relative "slash_command"
require "minitest/autorun"

class SlashCommandTest < Minitest::Test
  def setup
    $bot.test_mode.reset
  end

  def test_echoes_the_command_text_as_the_response_payload
    frames = $bot.test_mode.simulate_envelope(
      type: "slash_commands",
      accepts_response_payload: true,
      payload: { command: "/echo", text: "hello" },
    )

    assert_equal({ text: "echo: hello" }, frames.first[:payload])
  end
end
