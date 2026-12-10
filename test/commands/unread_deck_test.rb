# frozen_string_literal: true

require 'test_helper'

class UnreadDeckCommandTest < Minitest::Test
  PNG_BYTES = "\x89PNG\r\n\x1a\n".b
  ALLOWED_OPS = %w[slack.read].freeze
  WORKSPACE_PATTERN = /\A[A-Za-z0-9 ._-]{1,40}\z/
  AVATAR_PATTERN = %r{\Adata:image/(png|jpeg|gif|webp);base64,[A-Za-z0-9+/=]+\z}
  TS_PATTERN = /\A\d{10}\.\d+\z/
  ID_PATTERN = /\Aslack-[0-9a-f]{12}\z/

  def setup
    @mock_client = MockApiClient.new
    @output = test_output
    @workspace = mock_workspace('test')
    @old_cache_home = ENV.fetch('XDG_CACHE_HOME', nil)
    @cache_home = Dir.mktmpdir('slk-deck-test')
    ENV['XDG_CACHE_HOME'] = @cache_home
    stub_default_apis
  end

  def teardown
    ENV['XDG_CACHE_HOME'] = @old_cache_home
    FileUtils.remove_entry(@cache_home) if @cache_home && File.directory?(@cache_home)
  end

  def runner
    @runner ||= build_runner(@workspace)
  end

  def build_runner(workspace)
    workspaces = workspace.is_a?(Array) ? workspace : [workspace]
    Slk::Runner.new(output: @output, api_client: @mock_client,
                    cache_store: Slk::Services::CacheStore.new(paths: temp_paths),
                    config: mock_config).tap do |built|
      built.define_singleton_method(:workspace) do |name = nil|
        name ? workspaces.find { |candidate| candidate.name == name } : workspaces.first
      end
      built.define_singleton_method(:all_workspaces) { workspaces }
    end
  end

  def mock_config
    config = Object.new
    config.define_singleton_method(:emoji_dir) { nil }
    config.define_singleton_method(:on_warning=) { |_| nil }
    config.define_singleton_method(:[]) { |_| nil }
    config.define_singleton_method(:primary_workspace) { 'test' }
    config
  end

  def temp_paths
    @temp_paths ||= TempPaths.new
  end

  def io_string = @output.instance_variable_get(:@io).string
  def err_string = @output.instance_variable_get(:@err).string

  def execute_with_args(args)
    Slk::Commands::Unread.new(args, runner: runner).execute
  end

  def deck(args = ['--deck'])
    assert_equal 0, execute_with_args(args)
    JSON.parse(io_string)
  end

  def item_titled(parsed, title)
    parsed['items'].find { |item| item['title'] == title }
  end

  def stub_default_apis
    stub_counts
    @mock_client.stub('subscriptions.thread.getView',
                      { 'ok' => true, 'threads' => [], 'total_unread_replies' => 0 })
    @mock_client.stub('users.prefs.get', { 'prefs' => { 'muted_channels' => '' } })
    @mock_client.stub('conversations.history', { 'ok' => true, 'messages' => [] })
    @mock_client.stub('conversations.info', { 'ok' => false, 'error' => 'channel_not_found' })
    @mock_client.stub('users.info', { 'ok' => true })
    @mock_client.stub('auth.test', { 'ok' => true, 'user_id' => 'U0TEST00001' })
    @mock_client.stub('team.info', { 'ok' => true, 'team' => { 'id' => 'T0TEST0001', 'domain' => 'acme' } })
  end

  def stub_counts(channels: [], ims: [], mpims: [])
    @mock_client.stub('client.counts',
                      { 'ok' => true, 'channels' => channels, 'ims' => ims, 'mpims' => mpims })
  end

  def stub_history(by_channel)
    @mock_client.stub('conversations.history', lambda do |params|
      messages = by_channel.fetch(params[:channel], [])
      limit = params[:limit]
      { 'ok' => true, 'messages' => limit ? messages.first(limit) : messages }
    end)
  end

  def stub_conversations(by_id)
    @mock_client.stub('conversations.info', lambda do |params|
      channel = by_id[params[:channel]]
      next { 'ok' => false, 'error' => 'channel_not_found' } unless channel

      { 'ok' => true, 'channel' => channel }
    end)
  end

  def stub_users(by_id)
    @mock_client.stub('users.info', lambda do |params|
      user = by_id[params[:user]]
      next { 'ok' => false, 'error' => 'user_not_found' } unless user

      { 'ok' => true, 'user' => user }
    end)
  end

  def user(id, handle, name)
    { 'id' => id, 'name' => handle, 'profile' => { 'display_name' => name, 'real_name' => name } }
  end

  def msg(timestamp, user_id, text)
    { 'ts' => timestamp, 'user' => user_id, 'text' => text }
  end

  def cache_avatar(user_id)
    dir = File.join(@cache_home, 'slk', 'images')
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "avatar-#{user_id}.png"), PNG_BYTES)
  end

  def stub_unread_everything(mpim_name: 'project alpha')
    stub_counts(
      channels: [{ 'id' => 'C0ENG00001', 'has_unreads' => true, 'mention_count' => 1,
                   'latest' => '1700000002.000200' }],
      ims: [{ 'id' => 'D0ENG00001', 'has_unreads' => true, 'mention_count' => 0,
              'latest' => '1700000004.000400' }],
      mpims: [{ 'id' => 'G0ENG00001', 'has_unreads' => true, 'mention_count' => 0,
                'latest' => '1700000003.000300' }]
    )
    stub_conversations(
      'C0ENG00001' => { 'id' => 'C0ENG00001', 'name' => 'eng' },
      'D0ENG00001' => { 'id' => 'D0ENG00001', 'user' => 'U0TEST00001' },
      'G0ENG00001' => { 'id' => 'G0ENG00001', 'is_mpim' => true, 'name' => mpim_name,
                        'properties' => { 'has_custom_mpdm_name' => true } }
    )
    stub_users(
      'U0TEST00001' => user('U0TEST00001', 'ada', 'Ada Lovelace'),
      'U0TEST00002' => user('U0TEST00002', 'grace', 'Grace Hopper'),
      'U0TEST00003' => user('U0TEST00003', 'alan', 'Alan Turing')
    )
    stub_history(
      'C0ENG00001' => [msg('1700000002.000200', 'U0TEST00002', 'hello &amp; welcome'),
                       msg('1700000001.000100', 'U0TEST00001', 'first note')],
      'D0ENG00001' => [msg('1700000004.000400', 'U0TEST00001', 'ping')],
      'G0ENG00001' => [msg('1700000003.000300', 'U0TEST00002', 'group note')]
    )
    @mock_client.stub('subscriptions.thread.getView', {
                        'ok' => true, 'total_unread_replies' => 1,
                        'threads' => [{ 'root_msg' => { 'channel' => 'C0ENG00001',
                                                        'thread_ts' => '1700000000.000100',
                                                        'ts' => '1700000000.000100',
                                                        'user' => 'U0TEST00001', 'text' => 'thread parent' },
                                        'unread_replies' => [{ 'ts' => '1700000005.000500',
                                                               'user' => 'U0TEST00003',
                                                               'text' => 'thread reply' }] }]
                      })
  end

  def test_deck_prints_one_json_document
    parsed = deck
    assert_equal 'triage-deck', parsed['type']
    assert_equal 'slk unread', parsed['title']
    assert_kind_of Array, parsed['items']
  end

  def test_deck_contract_every_field
    stub_unread_everything
    cache_avatar('U0TEST00002')
    parsed = deck
    items = parsed['items']
    assert_equal 4, items.length
    assert_equal ['#eng thread', 'Ada Lovelace', '#project alpha', '#eng'].sort, items.map { |i| i['title'] }.sort
    items.each { |item| assert_contract(item) }
  end

  def assert_contract(item)
    assert_match ID_PATTERN, item['id']
    assert_operator item['id'].length, :<=, 40
    assert_equal 'slack', item['source']
    assert_kind_of String, item['title']
    assert_operator item['title'].length, :<=, 300
    refute_includes item['title'], "\n"
    assert_operator item['from'].length, :<=, 120
    assert_match(TS_PATTERN, item['at'])
    assert_match(WORKSPACE_PATTERN, item['workspace'])
    assert_includes [nil, 'Mention', 'DM'], item['badge']
    assert_operator item['summary'].length, :<=, 280
    refute_includes item['summary'], "\n"
    assert_operator item['body'].length, :<=, 8000
    assert_operator item['body'].lines.length, :<=, 5
    assert(item['body'].lines.all? { |line| line.match?(/\A[^:]+: /) })
    assert item['url'].start_with?('https://')
    assert_includes item['url'], '.slack.com/archives/'
    assert_equal true, item['unread']
    assert_kind_of Array, item['actions']
    assert_operator item['actions'].length, :<=, 6
    item['actions'].each do |action|
      assert_kind_of String, action['label']
      if action['direct']
        assert_includes ALLOWED_OPS, action['direct']['op']
      else
        refute_empty action['prompt'].to_s
      end
    end
    reply = item['reply']
    assert_kind_of String, reply['placeholder']
    assert_operator reply['placeholder'].length, :<=, 80
    refute_empty reply['draftPrompt']
    refute_empty reply['sendPrompt']
    assert_includes reply['draftPrompt'], item['title'].delete_suffix(' thread')
  end

  def test_deck_contract_avatar_data_prefix_and_size
    stub_unread_everything
    cache_avatar('U0TEST00002')
    parsed = deck
    channel = item_titled(parsed, '#eng')
    assert_match AVATAR_PATTERN, channel['avatarData']
    assert_operator channel['avatarData'].length, :<=, 32_768
    assert_equal "data:image/png;base64,#{[PNG_BYTES].pack('m0')}", channel['avatarData']
  end

  def test_deck_avatar_failure_omits_avatar_data
    stub_unread_everything
    @mock_client.stub('users.info', Slk::ApiError.new('user_not_found'))
    parsed = deck
    assert_equal 4, parsed['items'].length
    parsed['items'].each { |item| refute item.key?('avatarData'), "#{item['title']} kept avatarData" }
  end

  def test_deck_workspace_name_outside_regex_is_omitted
    @workspace = mock_workspace('acme!')
    @runner = nil
    stub_unread_everything
    parsed = deck
    assert_equal 4, parsed['items'].length
    parsed['items'].each { |item| refute item.key?('workspace'), "#{item['title']} kept workspace" }
  end

  def test_deck_workspace_name_inside_regex_is_kept
    stub_unread_everything
    parsed = deck
    assert_equal 'test', item_titled(parsed, '#eng')['workspace']
  end

  def test_deck_empty_unread_gives_empty_items
    parsed = deck
    assert_equal [], parsed['items']
    assert_equal 'triage-deck', parsed['type']
  end

  def test_deck_caps_at_the_validator_limit_keeping_the_newest
    conversations = (1..30).map { |i| [format('C0ENG%05d', i), format('17000000%02d.000100', i)] }
    stub_counts(channels: conversations.map do |id, at|
      { 'id' => id, 'has_unreads' => true, 'latest' => at }
    end)
    stub_history(conversations.to_h { |id, at| [id, [msg(at, 'U0TEST00001', "note for #{id}")]] })
    parsed = deck
    assert_equal 25, parsed['items'].length
    assert_equal '1700000030.000100', parsed['items'].first['at']
    assert_equal '1700000006.000100', parsed['items'].last['at']
  end

  def test_deck_workspace_option_limits_to_one_workspace
    other = mock_workspace('other')
    stub_counts(channels: [{ 'id' => 'C0ENG00001', 'has_unreads' => true, 'latest' => '1700000002.000200' }])
    stub_conversations('C0ENG00001' => { 'id' => 'C0ENG00001', 'name' => 'eng' })
    stub_history('C0ENG00001' => [msg('1700000002.000200', 'U0TEST00001', 'hello')])
    @runner = build_runner([@workspace, other])
    assert_equal 0, execute_with_args(%w[--deck -w other])
    parsed = JSON.parse(io_string)
    assert_equal 1, parsed['items'].length
    assert_equal 'other', parsed['items'].first['workspace']
    assert_equal ['other'], @mock_client.calls.map { |call| call[:workspace] }.uniq
  end

  def test_deck_dm_badge_and_title
    stub_unread_everything
    parsed = deck
    dm = item_titled(parsed, 'Ada Lovelace')
    assert_equal 'DM', dm['badge']
    assert_equal 'U0TEST00001', dm['userId']
    assert_equal 'https://acme.slack.com/archives/D0ENG00001/p1700000004000400', dm['url']
  end

  def test_deck_thread_url_carries_thread_ts
    stub_unread_everything
    parsed = deck
    thread = item_titled(parsed, '#eng thread')
    assert_equal '1700000005.000500', thread['at']
    assert_equal 'https://acme.slack.com/archives/C0ENG00001/p1700000005000500' \
                 '?thread_ts=1700000000.000100', thread['url']
    assert_includes thread['reply']['draftPrompt'], 'thread 1700000000.000100'
    assert_equal 'Alan Turing', thread['from']
  end

  def test_deck_channel_item_fields
    stub_unread_everything
    parsed = deck
    channel = item_titled(parsed, '#eng')
    assert_equal 'Mention', channel['badge']
    assert_equal 'Grace Hopper', channel['from']
    assert_equal 'U0TEST00002', channel['userId']
    assert_equal '1700000002.000200', channel['at']
    assert_equal 'hello & welcome', channel['summary']
    assert_equal "Ada Lovelace: first note\nGrace Hopper: hello & welcome", channel['body']
    assert_equal 'https://acme.slack.com/archives/C0ENG00001/p1700000002000200', channel['url']
    assert_match ID_PATTERN, channel['id']
    mark = channel['actions'].find { |action| action['label'] == 'Mark read' }
    assert_equal({ 'op' => 'slack.read', 'workspace' => 'test', 'channel' => 'C0ENG00001' }, mark['direct'])
    draft = channel['actions'].find { |action| action['label'] == 'Draft reply' }
    assert_includes draft['prompt'], '#eng (C0ENG00001, workspace test).'
    assert_equal 'Reply in #eng', channel['reply']['placeholder']
  end

  def test_deck_group_dm_title_uses_the_custom_name
    stub_unread_everything
    parsed = deck
    group = item_titled(parsed, '#project alpha')
    assert_equal 'https://acme.slack.com/archives/G0ENG00001/p1700000003000300', group['url']
  end

  def test_deck_newest_first
    stub_unread_everything
    parsed = deck
    ats = parsed['items'].map { |item| item['at'].to_f }
    assert_equal ats.sort.reverse, ats
    assert_equal '#eng thread', parsed['items'].first['title']
  end

  def test_deck_does_not_mark_anything_read
    stub_unread_everything
    deck
    marking = %w[conversations.mark conversations.read subscriptions.thread.mark chat.postMessage chat.update]
    called = @mock_client.calls.map { |call| call[:method] } & marking
    assert_empty called, "deck called a write endpoint: #{called.inspect}"
    refute(@mock_client.calls.any? { |call| call[:method] == 'conversations.mark' })
  end

  def test_deck_default_limit_is_five
    stub_counts(channels: [{ 'id' => 'C0ENG00001', 'has_unreads' => true, 'latest' => '1700000007.000700' }])
    stub_conversations('C0ENG00001' => { 'id' => 'C0ENG00001', 'name' => 'eng' })
    stub_history('C0ENG00001' => 7.downto(1).map { |i| msg("170000000#{i}.00010#{i}", 'U0TEST00001', "note #{i}") })
    parsed = deck
    limit = @mock_client.calls.find { |call| call[:method] == 'conversations.history' }[:params][:limit]
    assert_equal 5, limit
    assert_equal 5, item_titled(parsed, '#eng')['body'].lines.length
  end

  def test_deck_honours_limit_option
    stub_counts(channels: [{ 'id' => 'C0ENG00001', 'has_unreads' => true, 'latest' => '1700000002.000200' }])
    stub_conversations('C0ENG00001' => { 'id' => 'C0ENG00001', 'name' => 'eng' })
    stub_history('C0ENG00001' => 7.downto(1).map { |i| msg("170000000#{i}.00010#{i}", 'U0TEST00001', "note #{i}") })
    parsed = deck(['--deck', '-n', '3'])
    limit = @mock_client.calls.find { |call| call[:method] == 'conversations.history' }[:params][:limit]
    assert_equal 3, limit
    assert_equal 3, item_titled(parsed, '#eng')['body'].lines.length
  end

  def test_deck_omits_url_when_team_domain_is_unknown
    stub_unread_everything
    @mock_client.stub('team.info', { 'ok' => false, 'error' => 'team_not_found' })
    parsed = deck
    assert_equal 4, parsed['items'].length
    parsed['items'].each { |item| refute item.key?('url'), "#{item['title']} kept url" }
  end

  def test_deck_clear_is_refused
    stub_unread_everything
    assert_equal 1, execute_with_args(%w[clear --deck])
    assert_includes err_string, 'read-only'
    assert_empty(@mock_client.calls.select { |call| call[:method] == 'conversations.mark' })
  end

  def test_deck_help_documents_the_flag
    assert_equal 0, execute_with_args(['--help'])
    assert_includes io_string, '--deck'
    assert_includes io_string, 'slk unread --deck'
  end
end
