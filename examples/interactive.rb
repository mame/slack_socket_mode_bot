# interactive button example
#
# Enable "Interactivity & Shortcuts" in https://api.slack.com/apps/.
# Mention the bot to get a button; clicking it posts a reply.

require "slack_socket_mode_bot"
require "logger"

# Slack's Bot User OAuth Token
# You can create one with: https://api.slack.com/apps/ - "OAuth & Permissions" - "OAuth Tokens for Your Workspace"
SLACK_BOT_TOKEN = ENV.fetch("SLACK_BOT_TOKEN")

# Slack's App-Level Token
# You can create one with: https://api.slack.com/apps/ - "Basic Information" - "App-Level Tokens"
SLACK_APP_TOKEN = ENV.fetch("SLACK_APP_TOKEN")

logger = Logger.new(STDOUT, level: Logger::Severity::INFO)

$bot = SlackSocketModeBot.new(token: SLACK_BOT_TOKEN, app_token: SLACK_APP_TOKEN, logger: logger) do |data|
  case data[:type]
  when "events_api"
    event = data[:payload][:event]
    if event[:type] == "app_mention"
      # Reply with a message that carries a button.
      $bot.call("chat.postMessage", {
        channel: event[:channel],
        blocks: [
          {
            type: "actions",
            elements: [
              { type: "button", text: { type: "plain_text", text: "Click me" }, action_id: "click_me" },
            ],
          },
        ],
      })
    end
  when "interactive"
    payload = data[:payload]
    # A button click arrives as a block_actions interaction.
    if payload[:type] == "block_actions" && payload[:actions].first[:action_id] == "click_me"
      $bot.call("chat.postMessage", { channel: payload[:channel][:id], text: "You clicked the button!" })
    end
  end

rescue Exception
  puts $!.full_message
end

# Start the communication. test_interactive.rb requires this with token: "test", which skips this.
$bot.run unless $bot.test_mode?
