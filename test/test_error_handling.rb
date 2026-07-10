require_relative "helper"

# Error and edge-case handling in the message loop
class ErrorHandlingTest < BotTest
  def test_hello_is_logged
    log = CaptureLogger.new
    connect(logger: log)
    @slack.deliver({ type: "hello" })
    pump
    assert log.infos.any? { |l| l.include?("hello") }
  end

  def test_disconnect_is_logged
    log = CaptureLogger.new
    connect(logger: log)
    @bot.define_singleton_method(:add_connection) { |*| @conns << FakeConn.new }
    @slack.deliver({ type: "disconnect" })
    pump
    assert log.infos.any? { |l| l.include?("disconnect") }
  end

  def test_non_json_message_is_ignored
    log = CaptureLogger.new
    connect(logger: log)
    @slack.deliver_raw("this is not json")
    pump
    assert log.warns.any? { |l| l.include?("non-JSON") }
    assert_empty @calls
  end

  # A close frame starts closing and a make-before-break replacement is opened.
  def test_close_frame_closes_and_opens_a_replacement
    log = CaptureLogger.new
    connect(logger: log)
    reopened = 0
    @bot.define_singleton_method(:add_connection) do |*|
      reopened += 1
      @conns << FakeConn.new
    end
    @slack.send_close
    pump
    assert log.infos.any? { |l| l.include?("websocket closed") }
    assert_operator reopened, :>=, 1, "a replacement connection should be opened"
  end

  # #run must pass a select timeout so an empty watch set never blocks forever.
  def test_run_passes_a_select_timeout
    connect
    timeouts = []
    @bot.define_singleton_method(:step) { [[], []] }
    orig = IO.method(:select)
    IO.define_singleton_method(:select) do |_r, _w, _e, t|
      timeouts << t
      raise "stop" if timeouts.size >= 2
      nil
    end
    assert_raises(RuntimeError) { @bot.run }
    assert timeouts.all? { |t| t && t > 0 }, "run must pass a positive select timeout"
  ensure
    IO.define_singleton_method(:select, orig)
  end

  # #run drives #step in a loop until something raises
  def test_run_loops_over_step_until_it_raises
    connect
    r, w = IO.pipe
    w.write("x") # keep the readable set non-empty so IO.select returns at once
    n = 0
    @bot.define_singleton_method(:step) do
      n += 1
      raise "stop" if n >= 3
      [[r], []]
    end
    assert_raises(RuntimeError) { @bot.run }
    assert_equal 3, n
  ensure
    r&.close
    w&.close
  end
end
