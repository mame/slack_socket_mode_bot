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

  # The replacement for a lost connection is stepped in the same #step, so its
  # handshake goes out at once. Left unstepped, with no other connection alive,
  # #run would wait SELECT_TIMEOUT on an empty watch set and the server could
  # drop the idle connection, failing the same way every time.
  def test_step_steps_the_replacement_for_a_lost_connection
    dead = FakeConn.new(alive: false)
    bot = reconnect_bot(target: 1, conns: [dead])
    fresh = FakeConn.new
    bot.define_singleton_method(:add_connection) { @conns << fresh }
    bot.step
    assert_equal [fresh], bot.instance_variable_get(:@conns)
    assert_equal 1, fresh.steps
  end

  # A closing connection keeps being stepped until it closes, and its
  # replacement is opened and stepped in the same #step (make-before-break).
  def test_step_steps_a_closing_connection_and_its_replacement
    closing = FakeConn.new(closing: true)
    bot = reconnect_bot(target: 1, conns: [closing])
    fresh = FakeConn.new
    bot.define_singleton_method(:add_connection) { @conns << fresh }
    bot.step
    assert_equal [closing, fresh], bot.instance_variable_get(:@conns)
    assert_equal 1, closing.steps
    assert_equal 1, fresh.steps
  end

  # A server that drops every new connection at once is not retried in a tight
  # loop: at most num_of_connections are opened per #step.
  def test_step_opens_at_most_num_of_connections
    bot = reconnect_bot(target: 2, conns: [FakeConn.new(alive: false)])
    opened = 0
    bot.define_singleton_method(:add_connection) do
      opened += 1
      @conns << FakeConn.new(alive: false)
    end
    bot.step
    assert_equal 2, opened
  end

  # The bound counts the existing connections too, so none is left unstepped.
  def test_step_steps_every_existing_connection
    conns = [FakeConn.new(closing: true), FakeConn.new, FakeConn.new]
    bot = reconnect_bot(target: 1, conns: conns.dup)
    bot.step
    assert_equal [1, 1, 1], conns.map(&:steps)
  end

  def test_step_raises_when_every_connection_is_lost
    bot = reconnect_bot(target: 1, conns: [FakeConn.new(alive: false)], logger: CaptureLogger.new)
    bot.define_singleton_method(:add_connection) { raise "boom" }
    assert_raises(SlackSocketModeBot::Error) { bot.step }
  end
end
