# frozen_string_literal: true

require 'test_helper'

class ThreadCommandTest < Minitest::Test
  def setup
    @io = StringIO.new
    @err = StringIO.new
    @output = Slk::Formatters::Output.new(io: @io, err: @err, color: false)
    @mock_client = MockApiClient.new
  end

  def test_missing_target_shows_error
    command = build_command([])

    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'Usage: slk thread'
  end

  def test_non_url_target_shows_error
    command = build_command(['#general'])

    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'thread command requires a Slack message URL'
  end

  def test_channel_only_url_shows_error
    command = build_command(['https://test.slack.com/archives/C123'])

    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'thread command requires a Slack message URL'
  end

  def test_fetches_thread_via_replies_api
    stub_replies_response

    command = build_command(['https://test.slack.com/archives/C123/p1234000001000000'])
    stub_target_resolver(command, msg_ts: '1234000001.000000')

    result = command.execute

    assert_equal 0, result

    # Verify it called conversations.replies, not conversations.history
    methods_called = @mock_client.calls.map { |c| c[:method] }
    assert_includes methods_called, 'conversations.replies'
    refute_includes methods_called, 'conversations.history'
  end

  def test_displays_parent_and_all_replies
    stub_replies_response

    command = build_command(['https://test.slack.com/archives/C123/p1234000001000000'])
    stub_target_resolver(command, msg_ts: '1234000001.000000')

    result = command.execute

    assert_equal 0, result
    assert_includes @io.string, 'Parent message'
    assert_includes @io.string, 'First reply'
    assert_includes @io.string, 'Second reply'
  end

  def test_messages_display_in_chronological_order
    stub_replies_response

    command = build_command(['https://test.slack.com/archives/C123/p1234000001000000'])
    stub_target_resolver(command, msg_ts: '1234000001.000000')

    command.execute

    parent_pos = @io.string.index('Parent message')
    first_pos = @io.string.index('First reply')
    second_pos = @io.string.index('Second reply')
    assert parent_pos < first_pos, 'Parent should appear before First reply'
    assert first_pos < second_pos, 'First reply should appear before Second reply'
  end

  def test_works_with_thread_ts_url
    @mock_client.stub('conversations.replies', {
                        'ok' => true,
                        'messages' => [
                          { 'ts' => '1234000001.000000', 'user' => 'U123', 'text' => 'Parent',
                            'thread_ts' => '1234000001.000000' },
                          { 'ts' => '1234000002.000000', 'user' => 'U456', 'text' => 'Reply',
                            'thread_ts' => '1234000001.000000' }
                        ]
                      })

    command = build_command(['https://test.slack.com/archives/C123/p1234000002000000?thread_ts=1234000001.000000'])
    stub_target_resolver(command, msg_ts: '1234000002.000000', thread_ts: '1234000001.000000')

    result = command.execute

    assert_equal 0, result
    replies_call = @mock_client.calls.find { |c| c[:method] == 'conversations.replies' }
    assert replies_call, 'Expected conversations.replies to be called'
    assert_equal '1234000001.000000', replies_call[:params][:ts]
  end

  def test_json_output
    stub_replies_response

    command = build_command(['https://test.slack.com/archives/C123/p1234000001000000', '--json'])
    stub_target_resolver(command, msg_ts: '1234000001.000000')

    result = command.execute

    assert_equal 0, result
    output = JSON.parse(@io.string)
    assert_instance_of Array, output
    assert_equal 3, output.length
    assert_equal 'Parent message', output[0]['text']
    assert_equal 'First reply', output[1]['text']
    assert_equal 'Second reply', output[2]['text']
  end

  def test_help_text_renders
    command = build_command(['--help'])

    result = command.execute

    assert_equal 0, result
    assert_includes @io.string, 'slk thread [subscribe|unsubscribe] <url>'
    assert_includes @io.string, 'View a message thread'
  end

  def test_no_emoji_option_passes_through
    stub_replies_response

    command = build_command(['https://test.slack.com/archives/C123/p1234000001000000', '--no-emoji'])
    stub_target_resolver(command, msg_ts: '1234000001.000000')

    result = command.execute

    assert_equal 0, result
    options = command.instance_variable_get(:@options)
    assert options[:no_emoji]
  end

  def test_no_reactions_option_passes_through
    stub_replies_response

    command = build_command(['https://test.slack.com/archives/C123/p1234000001000000', '--no-reactions'])
    stub_target_resolver(command, msg_ts: '1234000001.000000')

    result = command.execute

    assert_equal 0, result
    options = command.instance_variable_get(:@options)
    assert options[:no_reactions]
  end

  def test_no_names_option_passes_through
    stub_replies_response

    command = build_command(['https://test.slack.com/archives/C123/p1234000001000000', '--no-names'])
    stub_target_resolver(command, msg_ts: '1234000001.000000')

    result = command.execute

    assert_equal 0, result
    options = command.instance_variable_get(:@options)
    assert options[:no_names]
  end

  def test_subscribe_follows_thread_without_posting
    stub_parent_lookup

    command = build_command(['subscribe', 'https://test.slack.com/archives/C123/p1234000001000000'])
    stub_target_resolver(command, msg_ts: '1234.0001')

    result = command.execute

    assert_equal 0, result
    assert_equal({ channel: 'C123', thread_ts: '1234.0001', last_read: '1234.0003' },
                 call_for('subscriptions.thread.add')[:params])
    refute(@mock_client.calls.any? { |c| c[:method] == 'chat.postMessage' })
    assert_includes @io.string, 'Subscribed to thread 1234.0001 in C123'
  end

  def test_subscribe_names_a_group_dm_by_its_name
    stub_parent_lookup
    @mock_client.stub('conversations.info', {
                        'ok' => true, 'channel' => { 'id' => 'C123', 'is_mpim' => true, 'name' => 'project alpha' }
                      })
    command = build_command(['subscribe', 'https://test.slack.com/archives/C123/p1234000001000000'])
    stub_target_resolver(command, msg_ts: '1234.0001')

    assert_equal 0, command.execute
    assert_includes @io.string, 'Subscribed to thread 1234.0001 in #project alpha'
  end

  def test_subscribe_uses_thread_ts_from_reply_url
    parent = '1234000001.000000'
    stub_parent_lookup(parent)

    url = "https://test.slack.com/archives/C123/p1234000002000000?thread_ts=#{parent}"
    command = build_command(['subscribe', url])
    stub_target_resolver(command, msg_ts: '1234000002.000000', thread_ts: parent)

    command.execute

    assert_equal parent, call_for('conversations.replies')[:params][:ts]
    assert_equal parent, call_for('subscriptions.thread.add')[:params][:thread_ts]
  end

  def test_unsubscribe_unfollows_thread
    stub_parent_lookup

    command = build_command(['unsubscribe', 'https://test.slack.com/archives/C123/p1234000001000000'])
    stub_target_resolver(command, msg_ts: '1234.0001')

    result = command.execute

    assert_equal 0, result
    assert_equal '1234.0001', call_for('subscriptions.thread.remove')[:params][:thread_ts]
    assert_includes @io.string, 'Unsubscribed from thread 1234.0001'
  end

  def test_subscribe_json_output
    stub_parent_lookup

    command = build_command(['subscribe', 'https://test.slack.com/archives/C123/p1234000001000000', '--json'])
    stub_target_resolver(command, msg_ts: '1234.0001')

    command.execute

    assert_equal({ 'subscribed' => true, 'workspace' => 'test', 'channel_id' => 'C123',
                   'thread_ts' => '1234.0001', 'last_read' => '1234.0003' }, JSON.parse(@io.string))
  end

  def test_subscribe_quiet_suppresses_confirmation
    stub_parent_lookup

    command = build_command(['subscribe', 'https://test.slack.com/archives/C123/p1234000001000000', '-q'])
    stub_target_resolver(command, msg_ts: '1234.0001')

    assert_equal 0, command.execute
    assert_empty @io.string
  end

  def test_subscribe_without_url_shows_usage
    result = build_command(['subscribe']).execute

    assert_equal 1, result
    assert_includes @err.string, 'Usage: slk thread subscribe <url>'
  end

  def test_subscribe_requires_message_url
    result = build_command(['subscribe', '#general']).execute

    assert_equal 1, result
    assert_includes @err.string, 'thread command requires a Slack message URL'
    assert_nil call_for('subscriptions.thread.add')
  end

  def test_subscribe_api_error_hints_at_session_token
    stub_parent_lookup
    @mock_client.stub('subscriptions.thread.add',
                      Slk::ApiError.new('not_allowed_token_type', code: :not_allowed_token_type))

    command = build_command(['subscribe', 'https://test.slack.com/archives/C123/p1234000001000000'])
    stub_target_resolver(command, msg_ts: '1234.0001')

    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'Failed to subscribe to thread: not_allowed_token_type'
    assert_includes @err.string, 'session (xoxc) token'
  end

  def test_unsubscribe_api_error_without_token_hint
    stub_parent_lookup
    @mock_client.stub('subscriptions.thread.remove', Slk::ApiError.new('channel_not_found', code: :channel_not_found))

    command = build_command(['unsubscribe', 'https://test.slack.com/archives/C123/p1234000001000000'])
    stub_target_resolver(command, msg_ts: '1234.0001')

    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'Failed to unsubscribe from thread: channel_not_found'
    refute_includes @err.string, 'xoxc'
  end

  def test_widget_parent_first
    stub_replies_response
    @mock_client.stub('team.info', { 'team' => { 'domain' => 'acme' } })
    spec = widget('1234.0001', '--debug')
    assert_equal 'slack-thread', spec['type']
    timestamps = spec['messages'].map { |message| message['ts'] }
    assert_equal %w[1234.0001 1234.0002 1234.0003], timestamps
    assert_equal '1234.0001', spec.dig('reply', 'direct', 'thread')
    assert_equal 'https://acme.slack.com/archives/C123/p12340001', spec['url']
  end

  def test_widget_reply_without_query_string
    @mock_client.stub('conversations.replies', lambda { |params|
      first = { 'ts' => '1234.0001', 'text' => 'parent' }
      last = { 'ts' => '1234.0002', 'thread_ts' => first['ts'] }
      { 'messages' => params[:ts] == last['ts'] ? [last] : [first, last] }
    })
    spec = widget('1234.0002')
    assert_equal 'parent', spec.dig('messages', 0, 'text')
    assert_equal '1234.0001', spec.dig('reply', 'direct', 'thread')
    calls = @mock_client.calls.count { |call| call[:method] == 'conversations.replies' }
    assert_equal 2, calls
  end

  def test_widget_single_post_without_media
    post = { 'ts' => '1234.0001', 'text' => '<@U123> :robot:', 'bot_profile' => { 'name' => 'Robot' },
             'reactions' => [{ 'name' => '+1', 'count' => 2, 'users' => ['U123'] }] }
    @mock_client.stub('conversations.replies', { 'messages' => [post] })
    @mock_client.stub('auth.test', { 'user_id' => 'U123' })
    @mock_client.stub('users.info', { 'ok' => true, 'user' => { 'name' => 'Ada' } })
    spec = widget(post['ts'], '--no-media')
    assert_equal post['ts'], spec.dig('reply', 'direct', 'thread')
    assert_equal 'Ada', spec.dig('users', 'U123')
    assert_empty spec.keys & %w[emoji theme workspaceIcon]
    message = spec.fetch('messages').fetch(0)
    refute message.key?('avatarData')
    assert_equal 'Robot', message['name']
    assert_equal '<@U123> 🤖', message['text']
    assert_equal [{ 'e' => '👍', 'n' => 2, 'on' => true }], message['reactions']
    refute call_for('users.prefs.get')
  end

  def test_no_media_requires_widget
    assert_equal 1, build_command(['--no-media']).execute
    assert_includes @err.string, '--no-media requires --widget'
  end

  def test_widget_mentions
    ids = ['W123'] + (1..100).map { |i| "U#{i}" }
    post = { 'ts' => '1234.0001', 'text' => ids.map { |id| "<@#{id}>" }.join(' ') }
    @mock_client.stub('conversations.replies', { 'messages' => [post] })
    @mock_client.stub('users.info', { 'ok' => true, 'user' => { 'name' => 'Ada' } })
    users = widget(post['ts'], '--no-media').fetch('users')
    assert_equal 100, users.size
    assert_equal ids.first(100), users.keys
    assert_equal 'Ada', users['W123']
  end

  def test_widget_auth_failure
    check_inactive_reactions(->(_) { raise Slk::ApiError, 'unavailable' })
  end

  def test_widget_missing_self
    check_inactive_reactions({})
  end

  def test_widget_other_user_reaction
    check_inactive_reactions({ 'user_id' => 'U456' })
  end

  MEDIA = { 'users.prefs.get' => 'theme', 'team.info' => 'workspaceIcon',
            'emoji.list' => 'emoji', 'users.info' => 'avatarData' }.freeze

  def test_widget_media
    check_media
  end

  MEDIA.each_key do |endpoint|
    define_method("test_widget_failure_#{endpoint.tr('.', '_')}") do
      check_media(endpoint, ->(_) { raise 'unavailable' })
    end
  end

  def test_widget_missing_avatar
    check_media('users.info', { 'ok' => false, 'error' => 'user_not_found' })
  end

  def test_widget_refuses_subscription
    assert_equal 1, build_command(%w[subscribe https://test.slack.com/archives/C123/p1234000001000000 --widget]).execute
    assert_empty @mock_client.calls
    assert_includes @err.string, 'read-only'
  end

  def test_help_lists_subscription_actions
    build_command(['--help']).execute

    assert_includes @io.string, 'subscribe <url>'
    assert_includes @io.string, 'unsubscribe <url>'
  end

  private

  def check_inactive_reactions(auth)
    item = { 'name' => '+1', 'count' => 1, 'users' => ['U123'] }
    post = { 'ts' => '1234.0001', 'reactions' => [item, item.merge('name' => 'wave')] }
    @mock_client.stub('conversations.replies', { 'messages' => [post] })
    @mock_client.stub('auth.test', auth)
    reactions = widget(post['ts'], '--no-media').dig('messages', 0, 'reactions')
    assert_equal([false, false], reactions.map { |reaction| reaction.fetch('on') })
    assert_equal(1, @mock_client.calls.count { |call| call[:method] == 'auth.test' })
  end

  def check_media(endpoint = nil, response = nil)
    stub_media
    @mock_client.stub(endpoint, response) if endpoint
    Dir.mktmpdir do |dir|
      paths = Struct.new(:cache_dir).new(dir)
      FileUtils.mkdir_p(["#{dir}/images", "#{dir}/test"])
      File.binwrite("#{dir}/images/team-T123.gif", 'GIF89a')
      File.binwrite("#{dir}/test/original.gif", 'GIF89a')
      cache = Slk::Services::AvatarCache
      icon = Slk::Services::WorkspaceIcon.new(api_client: nil, paths: paths)
      avatar = cache.new(api_client: @mock_client, paths: paths)
      avatar.define_singleton_method(:download) { |_| %w[GIF89a gif] }
      spec = Slk::Support::XdgPaths.stub(:new, paths) do
        Slk::Services::WorkspaceIcon.stub(:new, icon) do
          cache.stub(:new, avatar) { widget('1234.0001') }
        end
      end
      assert_media(spec, endpoint)
    end
  end

  def assert_media(spec, endpoint)
    fields = spec.merge(spec.fetch('messages').first)
    assert_equal MEDIA.values - [MEDIA[endpoint]], MEDIA.values & fields.keys
    assert_equal '#4A154B', fields.dig('theme', 'bar') unless endpoint == 'users.prefs.get'
    assert fields.dig('emoji', 'my_custom'), 'missing emoji' unless endpoint == 'emoji.list'
    assert call_for(endpoint) if endpoint
  end

  def stub_media
    post = { 'ts' => '1234.0001', 'user' => 'U12345678', 'text' => ':my_custom:' }
    @mock_client.stub('conversations.replies', { 'messages' => [post] })
    @mock_client.stub('team.info', { 'team' => { 'id' => 'T123' } })
    @mock_client.stub('emoji.list', { 'emoji' => { 'my_custom' => 'alias:original' } })
    prefs = { 'sidebar_theme_custom_values' => { 'column_bg' => '#4a154b' } }
    @mock_client.stub('users.prefs.get', { 'prefs' => prefs })
    @mock_client.stub('users.info', { 'user' => { 'profile' => { 'image_72' => 'https://example.com/avatar' } } })
  end

  def widget(timestamp, *flags)
    command = build_command(['https://test.slack.com/archives/C123/p1234000001000000', '--widget', *flags])
    stub_target_resolver(command, msg_ts: timestamp)
    assert_equal 0, command.execute, @err.string
    JSON.parse(@io.string)
  end

  def stub_parent_lookup(parent = '1234.0001')
    @mock_client.stub('conversations.replies', {
                        'ok' => true,
                        'messages' => [{ 'ts' => parent, 'thread_ts' => parent,
                                         'latest_reply' => '1234.0003', 'text' => 'Parent' }]
                      })
  end

  def call_for(method)
    @mock_client.calls.find { |c| c[:method] == method }
  end

  def stub_replies_response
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
  end

  def stub_target_resolver(command, msg_ts: nil, thread_ts: nil)
    command.define_singleton_method(:target_resolver) do
      resolver = Object.new
      ws = Slk::Models::Workspace.new(name: 'test', token: 'xoxb-test')
      result = Slk::Services::TargetResolver::Result.new(
        workspace: ws, channel_id: 'C123', thread_ts: thread_ts, msg_ts: msg_ts
      )
      resolver.define_singleton_method(:resolve) { |_target, **_opts| result }
      resolver
    end
  end

  def build_command(args)
    runner = build_runner
    Slk::Commands::Thread.new(args, runner: runner)
  end

  def build_runner
    token_store = Object.new
    workspace_list = [mock_workspace('test')]

    token_store.define_singleton_method(:workspace) do |name|
      workspace_list.find { |w| w.name == name } || workspace_list.first
    end
    token_store.define_singleton_method(:all_workspaces) { workspace_list }
    token_store.define_singleton_method(:workspace_names) { workspace_list.map(&:name) }
    token_store.define_singleton_method(:empty?) { workspace_list.empty? }
    token_store.define_singleton_method(:on_warning=) { |_| nil }

    config = Object.new
    config.define_singleton_method(:primary_workspace) { 'test' }
    config.define_singleton_method(:emoji_dir) { nil }
    config.define_singleton_method(:on_warning=) { |_| nil }
    config.define_singleton_method(:[]) { |_| nil }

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
end
