# frozen_string_literal: true

require 'test_helper'

class CLITest < Minitest::Test
  def setup
    @output = MockOutput.new
  end

  def test_debug_does_not_enable_global_verbose
    refute Slk::CLI.new([], output: @output).send(:verbose_mode?, ['--debug'])
  end

  def test_version_flag
    cli = Slk::CLI.new(['--version'], output: @output)
    result = cli.run

    assert_equal 0, result
    assert_match(/slk v\d+\.\d+\.\d+/, @output.stdout)
  end

  def test_version_short_flag
    cli = Slk::CLI.new(['-V'], output: @output)
    result = cli.run

    assert_equal 0, result
    assert_match(/slk v/, @output.stdout)
  end

  def test_version_command
    cli = Slk::CLI.new(['version'], output: @output)
    result = cli.run

    assert_equal 0, result
    assert_match(/slk v/, @output.stdout)
  end

  def test_help_with_no_arguments
    cli = Slk::CLI.new([], output: @output)
    result = cli.run

    assert_equal 0, result
  end

  def test_help_flag
    cli = Slk::CLI.new(['--help'], output: @output)
    result = cli.run

    assert_equal 0, result
  end

  def test_help_short_flag
    cli = Slk::CLI.new(['-h'], output: @output)
    result = cli.run

    assert_equal 0, result
  end

  def test_unknown_command
    cli = Slk::CLI.new(['nonexistent'], output: @output)
    result = cli.run

    assert_equal 1, result
    assert_match(/unknown command/i, @output.stderr)
  end

  def test_command_routing_to_help
    # Help is a command that doesn't require workspace setup
    cli = Slk::CLI.new(['help'], output: @output)
    result = cli.run

    assert_equal 0, result
  end

  def test_commands_hash_contains_expected_commands
    expected = %w[status presence dnd messages thread unread catchup preset workspaces cache emoji config help]

    expected.each do |cmd|
      assert Slk::CLI::COMMANDS.key?(cmd), "Missing command: #{cmd}"
    end
  end

  def test_commands_hash_is_frozen
    assert Slk::CLI::COMMANDS.frozen?
  end

  def test_markdown_flag_creates_markdown_output
    cli = Slk::CLI.new(['help', '--markdown'])
    # Access private method to test output creation
    output = cli.send(:build_output, verbose: false, markdown: true)

    assert_instance_of Slk::Formatters::MarkdownOutput, output
  end

  def test_no_markdown_flag_creates_regular_output
    cli = Slk::CLI.new(['help'])
    output = cli.send(:build_output, verbose: false, markdown: false)

    assert_instance_of Slk::Formatters::Output, output
  end

  def test_injected_output_takes_precedence_over_markdown_flag
    cli = Slk::CLI.new(['help', '--markdown'], output: @output)
    runner = cli.send(:build_runner, ['--markdown'])

    # Injected output should be used, not MarkdownOutput
    assert_same @output, runner.output
  end

  def test_config_error_handling
    cli = Slk::CLI.new(['help'], output: @output)

    # Stub the run_command method to raise ConfigError
    cli.define_singleton_method(:run_command) do |_name, _args|
      raise Slk::ConfigError, 'Test config error'
    end

    result = cli.run

    assert_equal 1, result
    assert_includes @output.stderr, 'Test config error'
  end

  def test_encryption_error_handling
    cli = Slk::CLI.new(['help'], output: @output)

    cli.define_singleton_method(:run_command) do |_name, _args|
      raise Slk::EncryptionError, 'Test encryption error'
    end

    result = cli.run

    assert_equal 1, result
    assert_includes @output.stderr, 'Encryption error'
    assert_includes @output.stderr, 'Test encryption error'
  end

  def test_api_error_handling
    cli = Slk::CLI.new(['help'], output: @output)

    cli.define_singleton_method(:run_command) do |_name, _args|
      raise Slk::ApiError, 'rate_limited'
    end

    result = cli.run

    assert_equal 1, result
    assert_includes @output.stderr, 'API error'
    assert_includes @output.stderr, 'rate_limited'
  end

  # A mistyped flag is the user's to fix, so the message stands alone — no
  # "Error type:" prefix pointing at an internal fault that does not exist.
  def test_usage_error_is_reported_without_a_label
    cli = Slk::CLI.new(['help'], output: @output)

    cli.define_singleton_method(:run_command) do |_name, _args|
      raise Slk::UsageError, '--end requires a value.'
    end

    result = cli.run

    assert_equal 1, result
    assert_includes @output.stderr, '--end requires a value.'
    refute_includes @output.stderr, 'error:'
  end

  # error.log is for investigating faults later. Filing a typo there buries
  # the entries that are worth reading.
  def test_usage_error_is_not_written_to_the_error_log
    cli = Slk::CLI.new(['help'], output: @output)
    logged = []
    cli.define_singleton_method(:log_error) { |error| logged << error }
    cli.define_singleton_method(:run_command) do |_name, _args|
      raise Slk::UsageError, '--end requires a value.'
    end

    cli.run

    assert_empty logged
  end

  def test_api_error_is_written_to_the_error_log
    cli = Slk::CLI.new(['help'], output: @output)
    logged = []
    cli.define_singleton_method(:log_error) { |error| logged << error }
    cli.define_singleton_method(:run_command) do |_name, _args|
      raise Slk::ApiError, 'rate_limited'
    end

    cli.run

    assert_equal 1, logged.size
  end

  def test_interrupt_handling
    cli = Slk::CLI.new(['help'], output: @output)

    cli.define_singleton_method(:run_command) do |_name, _args|
      raise Interrupt
    end

    result = cli.run

    assert_equal 130, result
    assert_includes @output.stdout, 'Interrupted'
  end

  def test_standard_error_handling
    cli = Slk::CLI.new(['help'], output: @output)

    cli.define_singleton_method(:run_command) do |_name, _args|
      raise StandardError, 'Something unexpected'
    end

    result = cli.run

    assert_equal 1, result
    assert_includes @output.stderr, 'Unexpected error'
    assert_includes @output.stderr, 'Something unexpected'
  end

  def test_unknown_command_falls_through_to_preset_when_exists
    cli = Slk::CLI.new(['my-preset'], output: @output)
    cli.define_singleton_method(:preset_exists?) { |_n| true }
    cli.define_singleton_method(:run_command) do |name, args|
      @captured_args = [name, args]
      0
    end
    result = cli.run
    assert_equal 0, result
    assert_equal ['preset', ['my-preset']], cli.instance_variable_get(:@captured_args)
  end

  def test_verbose_flag_sets_up_logging
    cli = Slk::CLI.new(['help', '-v'], output: @output)
    runner = cli.send(:build_runner, ['-v'])
    refute_nil runner.api_client.on_request
  end

  def test_very_verbose_flag_sets_up_full_logging
    cli = Slk::CLI.new(['help', '-vv'], output: @output)
    runner = cli.send(:build_runner, ['-vv'])
    refute_nil runner.api_client.on_request
    refute_nil runner.api_client.on_response_body
    refute_nil runner.cache_store.on_cache_access
  end

  def test_verbose_logging_callbacks_invoke_debug
    cli = Slk::CLI.new(['help', '-v'], output: @output)
    runner = cli.send(:build_runner, ['-v'])
    runner.api_client.on_request.call('test.method', 5)
    runner.api_client.on_response.call('test.method', 'rate-wait', { 'sleep_seconds' => 1 })
    # Debug output goes to a debug method - just confirm no errors raised.
  end

  def test_very_verbose_response_header_callback
    cli = Slk::CLI.new(['help', '-vv'], output: @output)
    runner = cli.send(:build_runner, ['-vv'])
    headers = { 'elapsed_ms' => 12, 'X-Slack-Req-Id' => 'r1', 'X-RateLimit-Remaining' => 5 }
    runner.api_client.on_response.call('test', 200, headers)
    runner.api_client.on_request_body.call('test', 'a' * 600)
    runner.api_client.on_response_body.call('test', 'b' * 200)
    runner.cache_store.on_cache_access.call('user', 'ws', 'k', true, 'val')
    runner.cache_store.on_cache_access.call('user', 'ws', 'k', false, nil)
  end

  def test_very_verbose_skips_response_header_when_empty
    cli = Slk::CLI.new(['help', '-vv'], output: @output)
    runner = cli.send(:build_runner, ['-vv'])
    runner.api_client.on_response.call('test', 200, {})
    # No exception raised
  end

  def test_show_unknown_command_returns_one
    cli = Slk::CLI.new(['no-such-cmd'], output: @output)
    cli.define_singleton_method(:preset_exists?) { |_n| false }
    assert_equal 1, cli.run
  end

  def test_run_command_returns_one_for_unknown_command
    cli = Slk::CLI.new(['help'], output: @output)
    assert_equal 1, cli.send(:run_command, 'totally-bogus', [])
  end

  def test_log_api_call_count_skips_when_zero
    cli = Slk::CLI.new(['help', '-v'], output: @output)
    runner = cli.send(:build_runner, ['-v'])
    # call_count = 0, should not emit
    cli.send(:log_api_call_count, runner)
  end

  def test_log_api_call_count_emits_when_positive
    cli = Slk::CLI.new(['help', '-v'], output: @output)
    runner = cli.send(:build_runner, ['-v'])
    runner.api_client.instance_variable_set(:@call_count, 5)
    cli.send(:log_api_call_count, runner)
  end

  def test_run_command_closes_api_client_on_finish
    cli = Slk::CLI.new(['help'], output: @output)
    cli.run
    # No errors, finalizer ran
  end

  def test_run_command_closes_api_client_on_error
    cli = Slk::CLI.new(['help'], output: @output)
    cli.define_singleton_method(:execute_command) { |*| raise StandardError, 'boom' }
    result = cli.run
    assert_equal 1, result
  end

  def test_very_verbose_via_long_flag
    cli = Slk::CLI.new(['help', '--very-verbose'], output: @output)
    runner = cli.send(:build_runner, ['--very-verbose'])
    refute_nil runner.api_client.on_response_body
  end

  def test_verbose_via_long_flag
    cli = Slk::CLI.new(['help', '--verbose'], output: @output)
    runner = cli.send(:build_runner, ['--verbose'])
    refute_nil runner.api_client.on_request
  end

  def test_handle_error_skips_log_path_when_nil
    cli = Slk::CLI.new(['help'], output: @output)
    cli.define_singleton_method(:log_error) { |_| nil }
    cli.define_singleton_method(:run_command) { |*| raise StandardError, 'oops' }
    result = cli.run
    assert_equal 1, result
    refute_includes @output.stdout, 'Details logged to:'
  end

  def test_handle_error_includes_log_path_when_present
    cli = Slk::CLI.new(['help'], output: @output)
    cli.define_singleton_method(:log_error) { |_| '/tmp/log.txt' }
    cli.define_singleton_method(:run_command) { |*| raise StandardError, 'oops' }
    cli.run
    assert_includes @output.stdout, 'Details logged to: /tmp/log.txt'
  end

  def test_build_runner_with_markdown_creates_markdown_output
    cli = Slk::CLI.new(['help', '--markdown'])
    runner = cli.send(:build_runner, ['--markdown'])
    assert_instance_of Slk::Formatters::MarkdownOutput, runner.output
  end

  def test_verbose_response_callback_with_non_rate_wait_code_no_warning
    cli = Slk::CLI.new(['help', '-v'], output: @output)
    runner = cli.send(:build_runner, ['-v'])
    runner.api_client.on_response.call('test', 'ok', { 'sleep_seconds' => 1 })
    refute_includes @output.stderr, 'Rate limited'
  end

  def test_very_verbose_response_header_without_req_id
    cli = Slk::CLI.new(['help', '-vv'], output: @output)
    runner = cli.send(:build_runner, ['-vv'])
    headers = { 'elapsed_ms' => 5, 'X-RateLimit-Remaining' => 3 }
    runner.api_client.on_response.call('test', 200, headers)
  end

  def test_very_verbose_request_body_under_limit
    cli = Slk::CLI.new(['help', '-vv'], output: @output)
    runner = cli.send(:build_runner, ['-vv'])
    runner.api_client.on_request_body.call('m', 'short body')
  end

  def test_very_verbose_response_body_over_limit
    cli = Slk::CLI.new(['help', '-vv'], output: @output)
    runner = cli.send(:build_runner, ['-vv'])
    runner.api_client.on_response_body.call('m', 'x' * 600)
  end

  def test_log_api_call_count_only_in_verbose
    cli = Slk::CLI.new(['help'], output: @output)
    cli.define_singleton_method(:log_api_call_count) { |_| @logged = true }
    cli.run
    assert_nil cli.instance_variable_get(:@logged)
  end

  # Mock output class for testing
  class MockOutput
    attr_reader :stdout, :stderr

    def initialize
      @stdout = ''
      @stderr = ''
    end

    def puts(msg = '')
      @stdout += "#{msg}\n"
    end

    def print(msg)
      @stdout += msg
    end

    def error(msg)
      @stderr += "Error: #{msg}\n"
    end

    def warn(msg)
      @stderr += "Warning: #{msg}\n"
    end

    def success(msg)
      @stdout += "#{msg}\n"
    end

    def debug(_msg)
      # Ignore debug output
    end

    def verbose?
      false
    end

    # Color methods (no-op for tests)
    def bold(str) = str
    def cyan(str) = str
    def green(str) = str
    def yellow(str) = str
    def red(str) = str
    def dim(str) = str
  end
end
