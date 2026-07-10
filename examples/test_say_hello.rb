# Offline test for say_hello.rb. Run with: ruby examples/test_say_hello.rb
ENV["SLACK_BOT_TOKEN"] = "test"
ARGV.replace(["C123"]) # say_hello.rb reads the target channel from ARGV[0]

require_relative "say_hello"
ARGV.clear # so minitest doesn't parse the channel as an option

require "minitest/autorun"

class SayHelloTest < Minitest::Test
  def test_posts_hello_to_the_target_channel
    posted = []
    $bot.test_mode.stub_web_api("chat.postMessage") {|data| posted << data; { ok: true } }

    say_hello

    assert_equal [{ channel: "C123", text: "hello" }], posted
  end
end
