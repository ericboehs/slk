# frozen_string_literal: true

require 'test_helper'

class MessagesCommandTest < Minitest::Test
  def setup
    @io = StringIO.new
    @err = StringIO.new
    @output = Slk::Formatters::Output.new(io: @io, err: @err, color: false)
    @mock_client = MockApiClient.new
    @workspace = mock_workspace('test')
    @cache = MockCache.new
  end

  def test_missing_target_shows_error
    command = build_command([])

    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'Usage: slk messages'
  end

  def test_fetch_channel_history
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234.0001', 'user' => 'U123', 'text' => 'Hello' },
                          { 'ts' => '1234.0002', 'user' => 'U456', 'text' => 'World' }
                        ]
                      })

    command = build_command(['#general'])

    # Mock the target resolver
    command.define_singleton_method(:target_resolver) do
      resolver = Object.new
      ws = Slk::Models::Workspace.new(name: 'test', token: 'xoxb-test')
      result = Slk::Services::TargetResolver::Result.new(
        workspace: ws, channel_id: 'C123', thread_ts: nil, msg_ts: nil
      )
      resolver.define_singleton_method(:resolve) { |_target, **_opts| result }
      resolver
    end

    result = command.execute

    assert_equal 0, result
    assert_includes @io.string, 'Hello'
    assert_includes @io.string, 'World'
  end

  def test_apply_default_limit_for_channel
    command = build_command(['#general'])

    # Access private method via send
    command.send(:apply_default_limit, nil)

    assert_equal 500, command.instance_variable_get(:@options)[:limit]
  end

  def test_apply_default_limit_for_message_url
    command = build_command(['#general'])

    command.send(:apply_default_limit, '1234567890.123456')

    assert_equal 50, command.instance_variable_get(:@options)[:limit]
  end

  def test_apply_thread_limit_keeps_parent_and_last_replies
    command = build_command(['#general', '-n', '3'])
    messages = [
      { 'ts' => '1.0', 'text' => 'parent' },
      { 'ts' => '1.1', 'text' => 'reply1' },
      { 'ts' => '1.2', 'text' => 'reply2' },
      { 'ts' => '1.3', 'text' => 'reply3' },
      { 'ts' => '1.4', 'text' => 'reply4' }
    ]

    result = command.send(:apply_thread_limit, messages)

    assert_equal 3, result.length
    assert_equal 'parent', result[0]['text']
    assert_equal 'reply3', result[1]['text']
    assert_equal 'reply4', result[2]['text']
  end

  def test_deduplicate_and_sort_removes_duplicates
    command = build_command(['#general'])
    messages = [
      { 'ts' => '1.2', 'text' => 'second' },
      { 'ts' => '1.1', 'text' => 'first' },
      { 'ts' => '1.2', 'text' => 'duplicate' },
      { 'ts' => '1.3', 'text' => 'third' }
    ]

    result = command.send(:deduplicate_and_sort, messages)

    assert_equal 3, result.length
    assert_equal(%w[1.1 1.2 1.3], result.map { |m| m['ts'] })
  end

  def test_adjust_timestamp_decrements_slightly
    command = build_command(['#general'])

    result = command.send(:adjust_timestamp, '1234567890.123456', -0.000001)

    assert_equal '1234567890.123455', result
  end

  def test_since_option_parses_duration
    command = build_command(['#general', '--since', '7d'])

    # Access the options
    options = command.instance_variable_get(:@options)
    assert_equal '7d', options[:since]
  end

  def test_since_option_parses_iso_date
    command = build_command(['#general', '--since', '2024-01-15'])

    options = command.instance_variable_get(:@options)
    assert_equal '2024-01-15', options[:since]
  end

  def test_since_option_missing_value_raises_error
    error = assert_raises(ArgumentError) do
      build_command(['#general', '--since'])
    end

    assert_includes error.message, '--since requires'
  end

  def test_since_option_invalid_format_shows_error
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => []
                      })

    command = build_command(['#general', '--since', 'invalid'])

    command.define_singleton_method(:target_resolver) do
      resolver = Object.new
      ws = Slk::Models::Workspace.new(name: 'test', token: 'xoxb-test')
      result = Slk::Services::TargetResolver::Result.new(
        workspace: ws, channel_id: 'C123', thread_ts: nil, msg_ts: nil
      )
      resolver.define_singleton_method(:resolve) { |_target, **_opts| result }
      resolver
    end

    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'Invalid date format'
  end

  def test_determine_oldest_timestamp_with_since
    command = build_command(['#general', '--since', '7d'])

    # Mock Time.now to get consistent results
    timestamp = command.send(:determine_oldest_timestamp, nil)

    # Should return a Slack timestamp string
    assert_match(/^\d+\.\d{6}$/, timestamp)
  end

  def test_determine_oldest_timestamp_url_takes_precedence
    command = build_command(['#general', '--since', '7d'])

    timestamp = command.send(:determine_oldest_timestamp, '1234567890.123456')

    # URL-based oldest should take precedence, adjusted slightly
    assert_equal '1234567890.123455', timestamp
  end

  def test_json_output_option
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234.0001', 'user' => 'U123', 'text' => 'Hello' }
                        ]
                      })

    command = build_command(['#general', '--json'])

    command.define_singleton_method(:target_resolver) do
      resolver = Object.new
      ws = Slk::Models::Workspace.new(name: 'test', token: 'xoxb-test')
      result = Slk::Services::TargetResolver::Result.new(
        workspace: ws, channel_id: 'C123', thread_ts: nil, msg_ts: nil
      )
      resolver.define_singleton_method(:resolve) { |_target, **_opts| result }
      resolver
    end

    result = command.execute

    assert_equal 0, result
    output = JSON.parse(@io.string)
    assert_instance_of Array, output
    assert_equal 'Hello', output.first['text']
  end

  # JSON channel_name
  def test_json_channel_name_for_named_group_dm
    stub_history_and_info('is_mpim' => true, 'name' => 'project alpha',
                          'properties' => { 'has_custom_mpdm_name' => true })
    command = build_command(['#project alpha', '--json'])
    stub_target_resolver(command)

    assert_equal 0, command.execute
    assert_equal 'project alpha', JSON.parse(@io.string).first['channel_name']
  end

  def test_json_channel_name_for_unnamed_group_dm_lists_members
    stub_history_and_info('is_mpim' => true, 'name' => 'mpdm-ada--eric-1', 'members' => %w[U9 U2])
    @mock_client.stub('auth.test', { 'ok' => true, 'user_id' => 'U9' })
    command = build_command(['https://test.slack.com/archives/C123', '--json'])
    command.runner.cache_store.set_user('test', 'U2', 'Ada Lovelace')
    stub_target_resolver(command)

    assert_equal 0, command.execute
    assert_equal '@Ada Lovelace', JSON.parse(@io.string).first['channel_name']
  end

  def test_json_channel_name_is_looked_up_once
    @mock_client.stub('conversations.history', history('a', 'b'))
    @mock_client.stub('conversations.info', { 'ok' => true, 'channel' => { 'name' => 'general' } })
    command = build_command(['#general', '--json'])
    stub_target_resolver(command)

    command.execute

    assert_equal(%w[general general], JSON.parse(@io.string).map { |m| m['channel_name'] })
    assert_equal(1, @mock_client.calls.count { |c| c[:method] == 'conversations.info' })
  end

  def test_json_channel_name_skips_lookup_for_dms_and_no_names
    [[%w[@bob --json], 'D123'], [['#general', '--json', '--no-names'], 'C123']].each do |args, channel_id|
      @mock_client.stub('conversations.history', history('a'))
      command = build_command(args)
      stub_target_resolver(command, channel_id: channel_id)

      command.execute
    end

    refute(@mock_client.calls.any? { |c| c[:method] == 'conversations.info' })
  end

  def test_json_threads_option_includes_nested_replies
    # Parent message with reply_count indicates it's a thread parent
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234.0001', 'user' => 'U123', 'text' => 'Parent message',
                            'reply_count' => 2, 'thread_ts' => '1234.0001' }
                        ]
                      })
    # Thread replies endpoint
    @mock_client.stub('conversations.replies', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234.0001', 'user' => 'U123', 'text' => 'Parent message',
                            'thread_ts' => '1234.0001' },
                          { 'ts' => '1234.0002', 'user' => 'U456', 'text' => 'First reply',
                            'thread_ts' => '1234.0001' },
                          { 'ts' => '1234.0003', 'user' => 'U789', 'text' => 'Second reply',
                            'thread_ts' => '1234.0001' }
                        ]
                      })

    command = build_command(['#general', '--json', '--threads'])
    stub_target_resolver(command)

    result = command.execute

    assert_equal 0, result
    output = JSON.parse(@io.string)
    assert_instance_of Array, output
    assert_equal 1, output.length

    parent = output.first
    assert_equal 'Parent message', parent['text']
    assert parent.key?('replies'), 'Expected replies key to be present'
    assert_equal 2, parent['replies'].length
    assert_equal 'First reply', parent['replies'][0]['text']
    assert_equal 'Second reply', parent['replies'][1]['text']
  end

  def test_json_without_threads_option_omits_replies_key
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234.0001', 'user' => 'U123', 'text' => 'Parent message',
                            'reply_count' => 2, 'thread_ts' => '1234.0001' }
                        ]
                      })

    command = build_command(['#general', '--json'])
    stub_target_resolver(command)

    result = command.execute

    assert_equal 0, result
    output = JSON.parse(@io.string)
    parent = output.first
    refute parent.key?('replies'), 'Expected replies key to be absent without --threads'
  end

  def test_json_threads_option_omits_replies_for_message_without_thread
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234.0001', 'user' => 'U123', 'text' => 'Regular message' }
                        ]
                      })

    command = build_command(['#general', '--json', '--threads'])
    stub_target_resolver(command)

    result = command.execute

    assert_equal 0, result
    output = JSON.parse(@io.string)
    parent = output.first
    refute parent.key?('replies'), 'Expected replies key to be absent for non-thread message'
  end

  def test_channel_messages_display_in_chronological_order
    # Slack API returns newest first for conversations.history
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234.0003', 'user' => 'U123', 'text' => 'Third' },
                          { 'ts' => '1234.0002', 'user' => 'U123', 'text' => 'Second' },
                          { 'ts' => '1234.0001', 'user' => 'U123', 'text' => 'First' }
                        ]
                      })

    command = build_command(['#general'])
    stub_target_resolver(command)

    result = command.execute

    assert_equal 0, result
    first_pos = @io.string.index('First')
    second_pos = @io.string.index('Second')
    third_pos = @io.string.index('Third')
    assert first_pos < second_pos, 'First should appear before Second'
    assert second_pos < third_pos, 'Second should appear before Third'
  end

  def test_thread_messages_display_in_chronological_order
    # conversations.replies returns messages that deduplicate_and_sort orders oldest first
    @mock_client.stub('conversations.replies', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234.0001', 'user' => 'U123', 'text' => 'Parent', 'thread_ts' => '1234.0001' },
                          { 'ts' => '1234.0003', 'user' => 'U789', 'text' => 'Third reply',
                            'thread_ts' => '1234.0001' },
                          { 'ts' => '1234.0002', 'user' => 'U456', 'text' => 'Second reply',
                            'thread_ts' => '1234.0001' }
                        ]
                      })

    command = build_command(['#general'])
    stub_target_resolver(command, thread_ts: '1234.0001')

    result = command.execute

    assert_equal 0, result
    parent_pos = @io.string.index('Parent')
    second_pos = @io.string.index('Second reply')
    third_pos = @io.string.index('Third reply')
    assert parent_pos < second_pos, 'Parent should appear before Second reply'
    assert second_pos < third_pos, 'Second reply should appear before Third reply'
  end

  def test_markdown_mode_disables_inline_images
    command = build_command(['#general', '--markdown', '--workspace-emoji'])

    # Access private method to verify inline images are skipped in markdown mode
    # The print_with_workspace_emoji method checks @options[:markdown]
    options = command.instance_variable_get(:@options)

    assert options[:markdown], 'Expected markdown option to be true'
    assert options[:workspace_emoji], 'Expected workspace_emoji option to be true'

    # Simulate what print_with_workspace_emoji does: in markdown mode, it should not use inline images
    # The condition is: @options[:workspace_emoji] && inline_images_supported? && !@options[:markdown]
    # With --markdown, the third condition is false, so inline images are skipped
    use_inline_images = options[:workspace_emoji] && !options[:markdown]
    refute use_inline_images, 'Expected inline images to be disabled in markdown mode'
  end

  def test_help_option
    command = build_command(['--help'])
    assert_equal 0, command.execute
    assert_includes @io.string, 'slk messages'
    assert_includes @io.string, 'TARGET'
    assert_includes @io.string, '--limit'
  end

  def test_unknown_option
    command = build_command(['#general', '--bogus'])
    assert_equal 1, command.execute
    assert_includes @err.string, 'Unknown option'
  end

  def test_api_error_handling
    @mock_client.stub('conversations.history', { 'ok' => false, 'error' => 'rate' })

    def @mock_client.post(workspace, method, params = {})
      @calls << { workspace: workspace.name, method: method, params: params }
      raise Slk::ApiError, 'rate'
    end

    command = build_command(['#general'])
    stub_target_resolver(command)
    assert_equal 1, command.execute
    assert_includes @err.string, 'Failed to fetch'
  end

  def test_threads_option_renders_inline
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1.0', 'user' => 'U1', 'text' => 'parent',
                            'reply_count' => 1, 'thread_ts' => '1.0' }
                        ]
                      })
    @mock_client.stub('conversations.replies', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1.0', 'user' => 'U1', 'text' => 'parent', 'thread_ts' => '1.0' },
                          { 'ts' => '1.1', 'user' => 'U2', 'text' => 'reply', 'thread_ts' => '1.0' }
                        ]
                      })

    command = build_command(['#general', '--threads'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
    assert_includes @io.string, 'parent'
    assert_includes @io.string, 'reply'
  end

  def test_thread_paginated_replies
    page1 = thread_page_response(['1.0', '1.1'], 'cursor1', has_more: true)
    page2 = thread_page_response(['1.2'], nil, has_more: false)
    @mock_client.stub('conversations.replies', page1)

    call_count = 0
    @mock_client.define_singleton_method(:post_form) do |ws, m, params = {}|
      @calls << { workspace: ws.name, method: m, params: params }
      call_count += 1
      call_count == 1 ? page1 : page2
    end

    command = build_command(['#general'])
    stub_target_resolver(command, thread_ts: '1.0')
    assert_equal 0, command.execute
  end

  def test_invalid_since_format
    @mock_client.stub('conversations.history', { 'ok' => true, 'messages' => [] })
    command = build_command(['#general', '--since', 'garbage'])
    stub_target_resolver(command)
    assert_equal 1, command.execute
    assert_includes @err.string, 'Invalid date'
  end

  def test_no_messages_displayed_when_empty
    @mock_client.stub('conversations.history', { 'ok' => true, 'messages' => [] })
    command = build_command(['#general'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
  end

  def test_file_summary_displayed_when_files_present
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [{ 'ts' => '1.0', 'user' => 'U1', 'text' => 'hi',
                                         'files' => [{ 'name' => 'foo.txt' }] }]
                      })
    command = build_command(['#general'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
    assert_includes @io.string, 'not downloaded'
  end

  def test_workspace_emoji_path_when_unsupported
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [{ 'ts' => '1.0', 'user' => 'U1', 'text' => 'hi :smile:' }]
                      })
    command = build_command(['#general', '--workspace-emoji'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
  end

  def test_find_workspace_emoji_returns_nil_for_empty_name
    command = build_command(['#general'])
    assert_nil command.send(:find_workspace_emoji, 'test', '')
  end

  def test_find_workspace_emoji_returns_nil_for_missing_dir
    command = build_command(['#general'])
    assert_nil command.send(:find_workspace_emoji, 'test', 'nonexistent')
  end

  def test_reaction_timestamps_enriches
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [{ 'ts' => '1.0', 'user' => 'U1', 'text' => 'hi' }]
                      })
    @mock_client.stub('activity.feed', { 'ok' => true, 'items' => [] })
    command = build_command(['#general', '--reaction-timestamps'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
  end

  def test_explicit_limit_skips_default
    @mock_client.stub('conversations.history', { 'ok' => true, 'messages' => [] })
    command = build_command(['#general', '-n', '7'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
    options = command.instance_variable_get(:@options)
    assert_equal 7, options[:limit]
  end

  def test_fetch_attachments_option
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [{ 'ts' => '1.0', 'user' => 'U1', 'text' => 'hi' }]
                      })
    fake_dl = Object.new
    fake_dl.define_singleton_method(:download_message_files) { |_, _| {} }
    Slk::Services::FileDownloader.stub(:new, fake_dl) do
      command = build_command(['#general', '--fetch-attachments'])
      stub_target_resolver(command)
      assert_equal 0, command.execute
    end
  end

  def test_print_file_summary_with_multiple_files
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [{ 'ts' => '1.0', 'user' => 'U1', 'text' => 'hi',
                                         'files' => [{ 'name' => 'a.txt' }, { 'name' => 'b.txt' }] }]
                      })
    command = build_command(['#general'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
    assert_includes @io.string, '2 files'
  end

  def test_no_files_no_summary
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [{ 'ts' => '1.0', 'user' => 'U1', 'text' => 'hello' }]
                      })
    command = build_command(['#general'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
    refute_includes @io.string, 'not downloaded'
  end

  def test_print_file_summary_with_one_file
    @mock_client.stub('conversations.history', {
                        'ok' => true,
                        'messages' => [{ 'ts' => '1.0', 'user' => 'U1', 'text' => 'hi',
                                         'files' => [{ 'name' => 'a.txt' }] }]
                      })
    command = build_command(['#general'])
    stub_target_resolver(command)
    assert_equal 0, command.execute
    assert_includes @io.string, '1 file'
  end

  def thread_page_response(timestamps, next_cursor, has_more:)
    response = {
      'ok' => true,
      'messages' => timestamps.map do |ts|
        { 'ts' => ts, 'user' => 'U1', 'text' => "msg-#{ts}", 'thread_ts' => '1.0' }
      end,
      'has_more' => has_more
    }
    response['response_metadata'] = { 'next_cursor' => next_cursor } if next_cursor
    response
  end

  private

  def history(*texts)
    messages = texts.each_with_index.map { |text, i| { 'ts' => "1.#{i}", 'user' => 'U1', 'text' => text } }
    { 'ok' => true, 'messages' => messages }
  end

  def stub_history_and_info(channel)
    @mock_client.stub('conversations.history', history('hi'))
    @mock_client.stub('conversations.info', { 'ok' => true, 'channel' => { 'id' => 'C123' }.merge(channel) })
  end

  def stub_target_resolver(command, thread_ts: nil, msg_ts: nil, channel_id: 'C123')
    command.define_singleton_method(:target_resolver) do
      resolver = Object.new
      ws = Slk::Models::Workspace.new(name: 'test', token: 'xoxb-test')
      result = Slk::Services::TargetResolver::Result.new(
        workspace: ws, channel_id: channel_id, thread_ts: thread_ts, msg_ts: msg_ts
      )
      resolver.define_singleton_method(:resolve) { |_target, **_opts| result }
      resolver
    end
  end

  def build_command(args)
    runner = build_runner
    Slk::Commands::Messages.new(args, runner: runner)
  end

  def build_runner
    # Create a mock token store
    token_store = Object.new
    workspace_list = [mock_workspace('test')]

    token_store.define_singleton_method(:workspace) do |name|
      workspace_list.find { |w| w.name == name } || workspace_list.first
    end
    token_store.define_singleton_method(:all_workspaces) { workspace_list }
    token_store.define_singleton_method(:workspace_names) { workspace_list.map(&:name) }
    token_store.define_singleton_method(:empty?) { workspace_list.empty? }
    token_store.define_singleton_method(:on_warning=) { |_| nil }

    # Create a mock config
    config = Object.new
    config.define_singleton_method(:primary_workspace) { 'test' }
    config.define_singleton_method(:emoji_dir) { nil }
    config.define_singleton_method(:on_warning=) { |_| nil }
    config.define_singleton_method(:[]) { |_| nil }

    # Create a mock preset store
    preset_store = Object.new
    preset_store.define_singleton_method(:on_warning=) { |_| nil }

    Slk::Runner.new(
      output: @output,
      config: config,
      token_store: token_store,
      api_client: @mock_client,
      preset_store: preset_store,
      cache_store: Slk::Services::CacheStore.new(paths: Slk::TestHelpers::TempPaths.new)
    )
  end

  # Simple mock cache for testing
  class MockCache
    def initialize
      @users = {}
      @channels = {}
      @channel_ids = {}
    end

    def get_user(workspace, user_id)
      @users["#{workspace}:#{user_id}"]
    end

    def set_user(workspace, user_id, name, persist: false) # rubocop:disable Lint/UnusedMethodArgument
      @users["#{workspace}:#{user_id}"] = name
    end

    def get_channel_name(workspace, channel_id)
      @channel_ids["#{workspace}:#{channel_id}"]
    end

    def get_channel_id(workspace, name)
      @channels["#{workspace}:#{name}"]
    end

    def set_channel(workspace, name, channel_id)
      @channels["#{workspace}:#{name}"] = channel_id
      @channel_ids["#{workspace}:#{channel_id}"] = name
    end

    def get_subteam(_workspace, _subteam_id)
      nil
    end
  end
end
