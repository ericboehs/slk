# frozen_string_literal: true

require 'test_helper'

class ReactCommandTest < Minitest::Test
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
    assert_includes @io.string, 'slk react'
    assert_includes @io.string, '--remove'
    assert_includes @io.string, '--dry-run'
  end

  def test_refuses_non_tty_without_yes
    cmd = build_command(['https://acme.slack.com/archives/C123/p1764878120441900', 'eyes'],
                        input: StringIO.new("y\n"))

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--yes'
    assert_empty @mock_client.calls
  end

  def test_refuses_all_workspaces
    cmd = build_command(['C123', '1764878120.441900', 'eyes', '--all', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--all'
  end

  def test_dry_run_normalizes_unicode_emoji
    cmd = build_command(['https://acme.slack.com/archives/C123/p1764878120441900', '👍', '--dry-run', '--json'])

    assert_equal 0, cmd.execute
    assert_empty @mock_client.calls
    json = JSON.parse(@io.string)
    assert_equal true, json['dry_run']
    assert_equal 'add', json['action']
    assert_equal '+1', json['emoji']
    assert_equal '1764878120.441900', json['timestamp']
  end

  # Slack rejects anything but its own name for a reaction with invalid_name,
  # and the built-in emoji map carries aliases and custom-looking names for the
  # same character, so these are worth pinning.
  def test_dry_run_maps_common_unicode_emoji_to_slack_names
    {
      '🎉' => 'tada', '👀' => 'eyes', '🔥' => 'fire', '🚀' => 'rocket',
      '❤️' => 'heart', '❤' => 'heart', '👍' => '+1', '👎' => '-1',
      '😂' => 'joy', '🙏' => 'pray', '✨' => 'sparkles', '💯' => '100',
      '🤔' => 'thinking_face', '👏' => 'clap', '✅' => 'white_check_mark',
      '🙌' => 'raised_hands', '👋' => 'wave', '👌' => 'ok_hand', '💪' => 'muscle',
      '🚶' => 'walking'
    }.each do |unicode, name|
      @io.truncate(0)
      @io.rewind
      cmd = build_command(['C123', '1764878120.441900', unicode, '--dry-run', '--json'])

      assert_equal 0, cmd.execute, "#{unicode} should be accepted"
      assert_equal name, JSON.parse(@io.string)['emoji'], "expected #{unicode} to map to #{name}"
    end
  end

  def test_dry_run_strips_colons_from_shortcode
    cmd = build_command(['C123', '1764878120.441900', ':eyes:', '--dry-run'])

    assert_equal 0, cmd.execute
    assert_empty @mock_client.calls
    assert_includes @io.string, 'Action:    add :eyes:'
    assert_includes @io.string, 'dry run'
  end

  def test_tty_prompt_yes_adds_reaction_from_url
    @mock_client.stub('reactions.add', { 'ok' => true })
    url = 'https://acme.slack.com/archives/C123/p1764878121000000?thread_ts=1764878120.441900'
    cmd = build_command([url, '✅'], input: FakeTty.new("y\n"))

    assert_equal 0, cmd.execute
    assert_includes @io.string, 'Add :white_check_mark: reaction? [y/N]'
    call = @mock_client.calls.find { |c| c[:method] == 'reactions.add' }
    # Reacts to the linked message (msg_ts), not the thread parent
    assert_equal(
      { channel: 'C123', timestamp: '1764878121.000000', name: 'white_check_mark' },
      call[:params]
    )
  end

  def test_json_on_a_tty_shows_the_preview_and_prompt_on_stderr
    @mock_client.stub('reactions.add', { 'ok' => true })
    cmd = build_command(['C123', '1764878120.441900', 'eyes', '--json'], input: FakeTty.new("y\n"))

    assert_equal 0, cmd.execute
    assert_includes @err.string, 'Action:    add :eyes:'
    assert_includes @err.string, 'Add :eyes: reaction? [y/N]'
    assert_equal true, JSON.parse(@io.string)['ok']
  end

  def test_tty_prompt_no_cancels
    cmd = build_command(['C123', '1764878120.441900', 'eyes'], input: FakeTty.new("n\n"))

    assert_equal 1, cmd.execute
    assert_empty @mock_client.calls
    assert_includes @io.string, 'Cancelled.'
  end

  def test_remove_with_yes_calls_reactions_remove
    @mock_client.stub('reactions.remove', { 'ok' => true })
    @cache_channels = { 'C123' => 'dev' }
    cmd = build_command(['#dev', '1764878120.441900', ':eyes:', '--remove', '-y', '--json'])

    assert_equal 0, cmd.execute
    call = @mock_client.calls.find { |c| c[:method] == 'reactions.remove' }
    assert_equal({ channel: 'C123', timestamp: '1764878120.441900', name: 'eyes' }, call[:params])
    json = JSON.parse(@io.string)
    assert_equal true, json['ok']
    assert_equal 'remove', json['action']
  end

  def test_rejects_channel_only_url
    cmd = build_command(['https://acme.slack.com/archives/C123', 'eyes', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, 'specific message'
  end

  def test_rejects_invalid_emoji_name
    cmd = build_command(['C123', '1764878120.441900', 'bad emoji!', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, 'Invalid emoji name'
  end

  def test_rejects_invalid_url_thread_ts
    %w[1234.0001 abc].each do |ts|
      url = "https://acme.slack.com/archives/C123/p1764878121000000?thread_ts=#{ts}"
      err = assert_raises(Slk::UsageError) { build_command([url, 'eyes', '--yes']).execute }
      assert_includes err.message, 'Invalid thread timestamp'
    end
  end

  def test_rejects_invalid_timestamp
    cmd = build_command(['C123', 'bogus', 'eyes', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, 'Invalid message timestamp'
  end

  # A ts Slack never issues cannot identify a message, so refuse it before the
  # API does with message_not_found.
  def test_rejects_a_timestamp_with_the_wrong_number_of_decimals
    cmd = build_command(['C123', '1764878120.44', 'eyes', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, 'Invalid message timestamp'
  end

  def test_unknown_option_and_usage_errors
    assert_equal 1, build_command(['--bogus']).execute
    assert_raises(Slk::UsageError) { build_command([]).execute }
    assert_raises(Slk::UsageError) { build_command(['https://acme.slack.com/archives/C123/p1764878120441900']).execute }
    assert_raises(Slk::UsageError) { build_command(%w[C123 1764878120.441900]).execute }
    assert_raises(Slk::UsageError) { build_command(['C123', '1764878120.441900', '   ', '--yes']).execute }
  end

  def test_remove_human_output_prints_removed
    @mock_client.stub('reactions.remove', { 'ok' => true })
    cmd = build_command(['C123', '1764878120.441900', 'eyes', '--remove', '--yes'])

    assert_equal 0, cmd.execute
    assert_includes @io.string, 'Removed :eyes: on acme/C123'
  end

  def test_missing_primary_workspace_raises_config_error
    @no_primary = true
    cmd = build_command(['C123', '1764878120.441900', 'eyes', '--yes'])

    assert_raises(Slk::ConfigError) { cmd.execute }
  end

  private

  def build_command(args, input: StringIO.new)
    Slk::Commands::React.new(args, runner: build_runner, input: input)
  end

  def build_runner
    ws = @workspace
    channels = @cache_channels || {}
    no_primary = @no_primary

    config = Object.new
    config.define_singleton_method(:primary_workspace) { no_primary ? nil : ws.name }
    config.define_singleton_method(:on_warning=) { |_| nil }

    token_store = Object.new
    token_store.define_singleton_method(:workspace) { |_| ws }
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
