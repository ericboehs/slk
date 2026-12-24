# frozen_string_literal: true

require 'test_helper'

class SendCommandTest < Minitest::Test
  class FakeTty < StringIO
    def tty? = true
  end

  def setup
    @io = StringIO.new
    @err = StringIO.new
    @output = Slk::Formatters::Output.new(io: @io, err: @err, color: false)
    @mock_client = MockApiClient.new
    @workspace = Slk::Models::Workspace.new(name: 'acme', token: 'xoxc-test', cookie: 'xoxd-test')
  end

  def test_help_prints_usage
    cmd = build_command(['--help'])

    assert_equal 0, cmd.execute
    assert_includes @io.string, 'slk send'
    assert_includes @io.string, '--dry-run'
    assert_includes @io.string, '--yes'
  end

  def test_refuses_non_tty_without_yes
    cmd = build_command(%w[C123 hello], input: StringIO.new("y\n"))

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--yes'
    assert_empty @io.string
    assert_empty @mock_client.calls
  end

  def test_refuses_all_workspaces
    cmd = build_command(['C123', 'hello', '--all', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--all'
  end

  def test_dry_run_previews_without_calling_api
    @cache_channels = { 'C123' => 'dev' }
    cmd = build_command(['#dev', 'Deploying now', '--dry-run'])

    assert_equal 0, cmd.execute
    assert_empty @mock_client.calls
    assert_includes @io.string, 'Workspace: acme'
    assert_includes @io.string, '#dev (C123)'
    assert_includes @io.string, 'Deploying now'
    assert_includes @io.string, 'dry run'
  end

  def test_preview_escapes_control_characters_in_the_message
    cmd = build_command(['C123', "one\e[2K\ntwo\u202E", '--dry-run'])

    assert_equal 0, cmd.execute
    lines = @io.string.lines.map(&:chomp)
    assert_includes lines, '  one\e[2K'
    assert_includes lines, '  two\u202E'
  end

  def test_dry_run_json_outputs_structured_preview
    cmd = build_command(['https://acme.slack.com/archives/C123/p1764878120441900', 'On it', '--dry-run', '--json'])

    assert_equal 0, cmd.execute
    assert_empty @mock_client.calls
    json = JSON.parse(@io.string)
    assert_equal true, json['dry_run']
    assert_equal 'acme', json['workspace']
    assert_equal 'C123', json['channel_id']
    assert_equal '1764878120.441900', json['thread_ts']
    assert_equal false, json['reply_broadcast']
    assert_equal 'On it', json['text']
  end

  def test_requires_a_target
    err = assert_raises(Slk::UsageError) { build_command(['--yes']).execute }
    assert_includes err.message, 'Usage: slk send <target> <message>'
  end

  def test_requires_message_text
    err = assert_raises(Slk::UsageError) { build_command(%w[C123 --yes]).execute }
    assert_includes err.message, '(or pass --stdin)'
  end

  def test_dry_run_thread_reply_shows_broadcast_no
    cmd = build_command(['https://acme.slack.com/archives/C123/p1764878120441900', 'On it', '--dry-run'])

    assert_equal 0, cmd.execute
    assert_includes @io.string, 'Broadcast: no'
  end

  def test_sent_without_ts_omits_the_ts_label
    @mock_client.stub('chat.postMessage', { 'ok' => true })

    assert_equal 0, build_command(%w[C123 hello --yes]).execute
    assert_includes @io.string, 'Sent to acme/C123'
    refute_includes @io.string, '[ts'
  end

  def test_tty_prompt_yes_sends_message
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878122.000100' })
    cmd = build_command(['C123', 'Ship it'], input: FakeTty.new("y\n"))

    assert_equal 0, cmd.execute
    assert_includes @io.string, 'Send this message? [y/N]'
    assert_includes @io.string, 'Sent to acme/C123'
    call = @mock_client.calls.find { |c| c[:method] == 'chat.postMessage' }
    assert_equal({ channel: 'C123', text: 'Ship it' }, call[:params])
  end

  def test_json_on_a_tty_shows_the_preview_and_prompt_on_stderr
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878122.000100' })
    cmd = build_command(['C123', 'Ship it', '--json'], input: FakeTty.new("y\n"))

    assert_equal 0, cmd.execute
    assert_includes @err.string, '  Ship it'
    assert_includes @err.string, 'Send this message? [y/N]'
    assert_equal true, JSON.parse(@io.string)['ok']
  end

  def test_refuses_quiet_without_yes
    [%w[--quiet], %w[--quiet --json]].each do |flags|
      stdin = FakeTty.new("y\n")
      cmd = build_command(['C123', 'Ship it', *flags], input: stdin)

      err = assert_raises(Slk::UsageError) { cmd.execute }
      assert_includes err.message, '--quiet needs --yes'
      assert_equal 0, stdin.pos, 'an unseen prompt takes no answer'
    end
    assert_empty @mock_client.calls
  end

  def test_quiet_with_yes_sends
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878122.000100' })

    assert_equal 0, build_command(['C123', 'Ship it', '--quiet', '--yes']).execute
    assert_equal 1, @mock_client.calls.size
    assert_empty @io.string
  end

  def test_tty_prompt_no_cancels_without_sending
    cmd = build_command(%w[C123 Oops], input: FakeTty.new("n\n"))

    assert_equal 1, cmd.execute
    assert_empty @mock_client.calls
    assert_includes @io.string, 'Cancelled.'
  end

  def test_yes_sends_thread_reply_from_url_with_thread_ts_param
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878125.000200' })
    url = 'https://acme.slack.com/archives/C123/p1764878121000000?thread_ts=1764878120.441900'
    cmd = build_command([url, 'Reply in thread', '--broadcast', '--yes'])

    assert_equal 0, cmd.execute
    call = @mock_client.calls.find { |c| c[:method] == 'chat.postMessage' }
    assert_equal(
      { channel: 'C123', text: 'Reply in thread', thread_ts: '1764878120.441900', reply_broadcast: true },
      call[:params]
    )
  end

  def test_yes_sends_thread_reply_from_message_permalink_url
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878125.000200' })
    url = 'https://acme.slack.com/archives/C123/p1764878120441900'
    cmd = build_command([url, 'Starting thread', '-y', '--json'])

    assert_equal 0, cmd.execute
    json = JSON.parse(@io.string)
    assert_equal true, json['ok']
    assert_equal '1764878120.441900', json['thread_ts']
    assert_equal '1764878125.000200', json['ts']
  end

  def test_stdin_reads_multiline_body
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878126.000300' })
    cmd = build_command(['C123', '--thread', '1764878120.441900', '--stdin', '--yes'],
                        input: StringIO.new("line 1\nline 2\n"))

    assert_equal 0, cmd.execute
    call = @mock_client.calls.find { |c| c[:method] == 'chat.postMessage' }
    assert_equal "line 1\nline 2", call[:params][:text]
    assert_equal '1764878120.441900', call[:params][:thread_ts]
  end

  def test_refuses_stdin_without_yes
    stdin = FakeTty.new("line 1\nline 2\n")
    cmd = build_command(['C123', '--stdin'], input: stdin)

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--stdin'
    assert_includes err.message, '--yes'
    assert_equal 0, stdin.pos, 'stdin should not be consumed'
    assert_empty @mock_client.calls
  end

  def test_stdin_is_allowed_with_dry_run
    cmd = build_command(['C123', '--stdin', '--dry-run'], input: StringIO.new('preview me'))

    assert_equal 0, cmd.execute
    assert_includes @io.string, 'preview me'
    assert_empty @mock_client.calls
  end

  def test_rejects_broadcast_without_thread
    cmd = build_command(['C123', 'hello', '--broadcast', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--broadcast'
  end

  def test_rejects_invalid_url_thread_ts
    %w[1234.0001 abc].each do |ts|
      url = "https://acme.slack.com/archives/C123/p1764878121000000?thread_ts=#{ts}"
      err = assert_raises(Slk::UsageError) { build_command([url, 'hello', '--yes']).execute }
      assert_includes err.message, 'Invalid thread timestamp'
    end
  end

  def test_rejects_invalid_url_message_ts_as_parent
    url = 'https://acme.slack.com/archives/C123/p1234000000'
    assert_raises(Slk::UsageError) { build_command([url, 'hello', '--yes']).execute }
  end

  def test_rejects_invalid_thread_ts
    cmd = build_command(['C123', 'hello', '--thread', 'not-a-ts', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, 'Invalid thread timestamp'
  end

  # Slack ts always carries six decimal digits, so a shorter form would fail at
  # the API with message_not_found. Refuse it here with a message that says why.
  def test_rejects_a_thread_ts_with_the_wrong_number_of_decimals
    cmd = build_command(['C123', 'hello', '--thread', '1764878120.44', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, 'Invalid thread timestamp'
  end

  def test_rejects_empty_message
    cmd = build_command(['C123', '   ', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, 'cannot be empty'
  end

  def test_rejects_both_positional_message_and_stdin
    cmd = build_command(['C123', 'inline', '--stdin', '--yes'], input: StringIO.new('piped'))

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--stdin'
  end

  def test_unknown_option_returns_error
    cmd = build_command(['C123', 'hi', '--bogus'])

    assert_equal 1, cmd.execute
    assert_includes @err.string, 'Unknown option: --bogus'
  end

  def test_missing_target_or_message_raises_usage_error
    assert_raises(Slk::UsageError) { build_command([]).execute }
    assert_raises(Slk::UsageError) { build_command(['C123']).execute }
  end

  def test_explicit_workspace_and_friendly_target_preview_with_broadcast
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878129.000100' })
    cmd = build_command(
      ['#uncached', 'Hello', '-w', 'acme', '-t', '1764878120.441900', '--broadcast', '--dry-run']
    )

    # Stub ChannelLookup via target_resolver so #uncached resolves to C999 without cache
    resolved = Slk::Services::TargetResolver::Result.new(
      workspace: @workspace, channel_id: 'C999', thread_ts: nil, msg_ts: nil
    )
    resolver = Object.new
    resolver.define_singleton_method(:resolve) { |*_a, **_kw| resolved }
    cmd.instance_variable_set(:@target_resolver, resolver)

    assert_equal 0, cmd.execute
    assert_includes @io.string, '#uncached (C999) (thread 1764878120.441900)'
    assert_includes @io.string, 'Broadcast: yes'
  end

  def test_missing_primary_workspace_raises_config_error
    @no_primary = true
    cmd = build_command(['C123', 'hi', '--yes'])

    assert_raises(Slk::ConfigError) { cmd.execute }
  end

  def test_unknown_workspace_keeps_the_workspace_error
    cmd = build_command(['C123', 'hi', '-w', 'bogus', '--yes'])

    err = assert_raises(Slk::ConfigError) { cmd.execute }
    assert_includes err.message, 'Unknown workspace: bogus'
  end

  private

  def build_command(args, input: StringIO.new)
    Slk::Commands::Send.new(args, runner: build_runner, input: input)
  end

  def build_runner
    ws = @workspace
    channels = @cache_channels || {}
    no_primary = @no_primary

    config = Object.new
    config.define_singleton_method(:primary_workspace) { no_primary ? nil : ws.name }
    config.define_singleton_method(:on_warning=) { |_| nil }

    token_store = Object.new
    token_store.define_singleton_method(:workspace) do |name|
      raise Slk::ConfigError, "Unknown workspace: #{name}" if name && name != ws.name

      ws
    end
    token_store.define_singleton_method(:empty?) { false }
    token_store.define_singleton_method(:on_warning=) { |_| nil }

    cache_store = Object.new
    cache_store.define_singleton_method(:get_channel_id) { |_w, name| channels.key(name) }
    cache_store.define_singleton_method(:get_channel_name) { |_w, id| channels[id] }
    cache_store.define_singleton_method(:on_warning=) { |_| nil }

    preset_store = Object.new
    preset_store.define_singleton_method(:on_warning=) { |_| nil }

    Slk::Runner.new(
      output: @output,
      config: config,
      token_store: token_store,
      api_client: @mock_client,
      cache_store: cache_store,
      preset_store: preset_store
    )
  end
end
