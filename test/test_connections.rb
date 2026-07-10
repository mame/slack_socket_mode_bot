require_relative "helper"

# Connection setup and count maintenance
class ConnectionsTest < BotTest
  def test_no_connections_without_app_token
    bot = TestBot.new(token: "xoxb")
    assert_empty bot.instance_variable_get(:@conns)
  end

  # A handler with no app token would hang (zero connections); fail loud instead.
  def test_raises_when_a_handler_is_given_without_app_token
    assert_raises(ArgumentError) { TestBot.new(token: "xoxb") {|_json| } }
  end

  # An app token with no handler would crash on the first event; fail loud instead.
  def test_raises_when_an_app_token_is_given_without_a_handler
    assert_raises(ArgumentError) { TestBot.new(token: "xoxb", app_token: "xapp") }
  end

  # No handler (Web API only) is fine without an app token.
  def test_no_handler_does_not_require_an_app_token
    TestBot.new(token: "xoxb")
  end

  def test_opens_num_of_connections_with_app_token
    connect(num: 3)
    assert_equal 3, @bot.instance_variable_get(:@conns).size
  end

  # Drive #replenish_connections with add_connection stubbed
  def reconnect_bot(target:, conns: [], logger: nil)
    bot = TestBot.new(token: "xoxb", logger: logger)
    bot.instance_variable_set(:@num_of_connections, target)
    bot.instance_variable_set(:@conns, conns)
    bot
  end

  # A closing connection does not count toward the target, so a replacement is
  # opened while it finishes closing (make-before-break).
  def test_closing_connection_gets_a_replacement
    bot = reconnect_bot(target: 1, conns: [FakeConn.new(closing: true)])
    bot.define_singleton_method(:add_connection) { @conns << FakeConn.new }
    bot.send(:replenish_connections)
    conns = bot.instance_variable_get(:@conns)
    assert_equal 2, conns.size, "the closing connection stays while a replacement opens"
    assert_equal 1, conns.count {|ws| !ws.closing? }
  end

  # Reopen connections up to the target count
  def test_self_heals_up_to_target
    bot = reconnect_bot(target: 3)
    bot.define_singleton_method(:add_connection) { @conns << FakeConn.new }
    bot.send(:replenish_connections)
    assert_equal 3, bot.instance_variable_get(:@conns).size
  end

  # Tolerate a single reopen failure when other connections survive
  def test_tolerates_single_failure_when_survivors_exist
    log = CaptureLogger.new
    bot = reconnect_bot(target: 4, conns: [FakeConn.new], logger: log)
    bot.define_singleton_method(:add_connection) { raise "boom" }
    bot.send(:replenish_connections)
    assert_equal 1, log.warns.size
  end

  # Fail loud when every connection is lost
  def test_raises_when_every_connection_is_lost
    bot = reconnect_bot(target: 4, conns: [], logger: CaptureLogger.new)
    bot.define_singleton_method(:add_connection) { raise "boom" }
    assert_raises(SlackSocketModeBot::Error) { bot.send(:replenish_connections) }
  end
end
