# frozen_string_literal: true

require 'test_helper'

class CacheStoreTest < Minitest::Test
  # User cache tests
  def test_get_user_returns_nil_for_unknown_user
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_nil store.get_user('workspace1', 'U123')
    end
  end

  def test_set_and_get_user
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_user('workspace1', 'U123', 'John Doe')
      assert_equal 'John Doe', store.get_user('workspace1', 'U123')
    end
  end

  def test_user_cached_returns_false_for_unknown_user
    with_temp_config do
      store = Slk::Services::CacheStore.new
      refute store.user_cached?('workspace1', 'U123')
    end
  end

  def test_user_cached_returns_true_after_set
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_user('workspace1', 'U123', 'John Doe')
      assert store.user_cached?('workspace1', 'U123')
    end
  end

  def test_user_cache_size
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_equal 0, store.user_cache_size('workspace1')

      store.set_user('workspace1', 'U123', 'John')
      store.set_user('workspace1', 'U456', 'Jane')

      assert_equal 2, store.user_cache_size('workspace1')
    end
  end

  def test_clear_user_cache_for_workspace
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_user('workspace1', 'U123', 'John')
      store.set_user('workspace2', 'U456', 'Jane')

      store.clear_user_cache('workspace1')

      assert_nil store.get_user('workspace1', 'U123')
      assert_equal 'Jane', store.get_user('workspace2', 'U456')
    end
  end

  def test_get_user_id_by_name_returns_nil_for_unknown_name
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_user('workspace1', 'U123', 'John Doe')

      assert_nil store.get_user_id_by_name('workspace1', 'Jane Smith')
    end
  end

  def test_get_user_id_by_name_returns_id_for_known_name
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_user('workspace1', 'U123', 'John Doe')
      store.set_user('workspace1', 'U456', 'Jane Smith')

      assert_equal 'U456', store.get_user_id_by_name('workspace1', 'Jane Smith')
    end
  end

  def test_get_user_id_by_name_isolates_workspaces
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_user('workspace1', 'U123', 'John Doe')
      store.set_user('workspace2', 'U456', 'John Doe')

      assert_equal 'U123', store.get_user_id_by_name('workspace1', 'John Doe')
      assert_equal 'U456', store.get_user_id_by_name('workspace2', 'John Doe')
    end
  end

  # Channel cache tests
  def test_get_channel_id_returns_nil_for_unknown_channel
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_nil store.get_channel_id('workspace1', 'general')
    end
  end

  def test_set_and_get_channel_id
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_channel('workspace1', 'general', 'C123ABC')
      assert_equal 'C123ABC', store.get_channel_id('workspace1', 'general')
    end
  end

  def test_get_channel_name_returns_name_for_id
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_channel('workspace1', 'general', 'C123ABC')
      assert_equal 'general', store.get_channel_name('workspace1', 'C123ABC')
    end
  end

  def test_channel_cache_size
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_equal 0, store.channel_cache_size('workspace1')

      store.set_channel('workspace1', 'general', 'C123')
      store.set_channel('workspace1', 'random', 'C456')

      assert_equal 2, store.channel_cache_size('workspace1')
    end
  end

  def test_clear_channel_cache_for_workspace
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_channel('workspace1', 'general', 'C123')
      store.set_channel('workspace2', 'random', 'C456')

      store.clear_channel_cache('workspace1')

      assert_nil store.get_channel_id('workspace1', 'general')
      assert_equal 'C456', store.get_channel_id('workspace2', 'random')
    end
  end

  # Persistence tests
  def test_user_cache_persists_to_file
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_user('workspace1', 'U123', 'John', persist: true)

      # Create new store - should load from file
      new_store = Slk::Services::CacheStore.new
      assert_equal 'John', new_store.get_user('workspace1', 'U123')
    end
  end

  def test_channel_cache_persists_automatically
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_channel('workspace1', 'general', 'C123')

      # Create new store - should load from file
      new_store = Slk::Services::CacheStore.new
      assert_equal 'C123', new_store.get_channel_id('workspace1', 'general')
    end
  end

  def test_set_channel_keeps_entries_already_on_disk
    with_temp_config do
      Slk::Services::CacheStore.new.set_channel('workspace1', 'general', 'C123')

      # A fresh store that writes before it reads must not clobber the file
      Slk::Services::CacheStore.new.set_channel('workspace1', 'random', 'C456')

      assert_equal 'C123', Slk::Services::CacheStore.new.get_channel_id('workspace1', 'general')
    end
  end

  # Group DM mpdm-* slugs
  def test_set_channel_refuses_group_dm_slugs
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_channel('workspace1', 'mpdm-ada--eric-1', 'C7')

      assert_nil store.get_channel_id('workspace1', 'mpdm-ada--eric-1')
      assert_equal 0, store.channel_cache_size('workspace1')
    end
  end

  def test_named_group_dm_names_can_be_cached
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_channel('workspace1', 'project alpha', 'C0123ABCDEF')

      assert_equal 'project alpha', store.get_channel_name('workspace1', 'C0123ABCDEF')
    end
  end

  def test_slugs_cached_by_older_versions_are_ignored_then_dropped
    with_temp_config do
      paths = Slk::Support::XdgPaths.new
      paths.ensure_cache_dir
      file = paths.cache_file('channels-workspace1.json')
      File.write(file, JSON.generate('mpdm-ada--eric-1' => 'C7', 'general' => 'C1'))
      store = Slk::Services::CacheStore.new

      assert_nil store.get_channel_name('workspace1', 'C7')
      assert_equal 'general', store.get_channel_name('workspace1', 'C1')

      store.set_channel('workspace1', 'random', 'C2')

      assert_equal({ 'general' => 'C1', 'random' => 'C2' }, JSON.parse(File.read(file)))
    end
  end

  # Subteam cache tests
  def test_get_subteam_returns_nil_for_unknown_subteam
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_nil store.get_subteam('workspace1', 'S123')
    end
  end

  def test_set_and_get_subteam
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_subteam('workspace1', 'S123', 'platform-team')
      assert_equal 'platform-team', store.get_subteam('workspace1', 'S123')
    end
  end

  def test_subteam_cache_persists_automatically
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_subteam('workspace1', 'S123', 'devops')

      # Create new store - should load from file
      new_store = Slk::Services::CacheStore.new
      assert_equal 'devops', new_store.get_subteam('workspace1', 'S123')
    end
  end

  def test_subteam_cache_isolates_workspaces
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_subteam('workspace1', 'S123', 'team-a')
      store.set_subteam('workspace2', 'S123', 'team-b')

      assert_equal 'team-a', store.get_subteam('workspace1', 'S123')
      assert_equal 'team-b', store.get_subteam('workspace2', 'S123')
    end
  end

  # Cache corruption warning tests
  def test_corrupted_user_cache_triggers_warning
    with_temp_config do |dir|
      # Create a corrupted cache file
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      File.write("#{cache_dir}/users-workspace1.json", 'not valid json{')

      warnings = []
      store = Slk::Services::CacheStore.new
      store.on_warning = ->(msg) { warnings << msg }

      # Accessing the cache should trigger the warning
      store.get_user('workspace1', 'U123')

      assert_equal 1, warnings.size
      assert_match(/User cache corrupted/, warnings.first)
    end
  end

  def test_corrupted_channel_cache_triggers_warning
    with_temp_config do |dir|
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      File.write("#{cache_dir}/channels-workspace1.json", 'not valid json{')

      warnings = []
      store = Slk::Services::CacheStore.new
      store.on_warning = ->(msg) { warnings << msg }

      store.get_channel_id('workspace1', 'general')

      assert_equal 1, warnings.size
      assert_match(/Channel cache corrupted/, warnings.first)
    end
  end

  def test_corrupted_subteam_cache_triggers_warning
    with_temp_config do |dir|
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      File.write("#{cache_dir}/subteams-workspace1.json", 'not valid json{')

      warnings = []
      store = Slk::Services::CacheStore.new
      store.on_warning = ->(msg) { warnings << msg }

      store.get_subteam('workspace1', 'S123')

      assert_equal 1, warnings.size
      assert_match(/Subteam cache corrupted/, warnings.first)
    end
  end

  def test_corrupted_cache_file_is_deleted
    with_temp_config do |dir|
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      corrupted_file = "#{cache_dir}/users-workspace1.json"
      File.write(corrupted_file, 'not valid json{')

      store = Slk::Services::CacheStore.new
      store.on_warning = ->(_msg) {} # suppress warning

      # Accessing the cache should delete the corrupted file
      store.get_user('workspace1', 'U123')

      refute File.exist?(corrupted_file), 'Corrupted cache file should be deleted'
    end
  end

  # Cache access logging tests
  def test_on_cache_access_callback_is_settable
    with_temp_config do
      store = Slk::Services::CacheStore.new
      callback = ->(type, _workspace, _key, hit, _value) { "#{type}: #{hit}" }
      store.on_cache_access = callback
      assert_equal callback, store.on_cache_access
    end
  end

  def test_on_cache_access_logs_cache_hit
    with_temp_config do
      store = Slk::Services::CacheStore.new
      accesses = []
      store.on_cache_access = ->(type, _workspace, _key, hit, value) { accesses << [type, hit, value] }

      store.set_user('workspace1', 'U123', 'John')
      store.get_user('workspace1', 'U123')

      assert_equal 1, accesses.size
      assert_equal ['user', true, 'John'], accesses.first
    end
  end

  def test_on_cache_access_logs_cache_miss
    with_temp_config do
      store = Slk::Services::CacheStore.new
      accesses = []
      store.on_cache_access = ->(type, _workspace, _key, hit, value) { accesses << [type, hit, value] }

      store.get_user('workspace1', 'U999')

      assert_equal 1, accesses.size
      assert_equal ['user', false, nil], accesses.first
    end
  end

  def test_meta_cache_set_and_get
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_meta('w1', 'self', 'U1')
      assert_equal 'U1', store.get_meta('w1', 'self')
    end
  end

  def test_meta_cache_ttl_expiration
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_meta('w1', 'k', 'v')
      assert_nil store.get_meta('w1', 'k', ttl: -1)
    end
  end

  def test_meta_cache_returns_nil_for_unknown_key
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_nil store.get_meta('w1', 'missing')
    end
  end

  def test_each_meta_returns_enumerator
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_meta('w1', 'a', 1)
      store.set_meta('w1', 'b', 2)
      keys = store.each_meta('w1').to_a.map(&:first)
      assert_includes keys, 'a'
      assert_includes keys, 'b'
    end
  end

  def test_corrupted_meta_cache_triggers_warning
    with_temp_config do |dir|
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      File.write("#{cache_dir}/meta-w1.json", 'not json')

      warnings = []
      store = Slk::Services::CacheStore.new
      store.on_warning = ->(m) { warnings << m }
      store.get_meta('w1', 'k')
      assert(warnings.any? { |m| m.include?('Meta cache corrupted') })
    end
  end

  def test_subteam_cache_set_and_get
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_subteam('w1', 'S1', 'team-handle')
      assert_equal 'team-handle', store.get_subteam('w1', 'S1')
    end
  end

  def test_clear_user_cache_globally
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_user('w1', 'U1', 'a', persist: true)
      store.set_user('w2', 'U2', 'b', persist: true)
      store.clear_user_cache
      assert_nil store.get_user('w1', 'U1')
      assert_nil store.get_user('w2', 'U2')
    end
  end

  def test_clear_channel_cache_globally
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_channel('w1', 'general', 'C1')
      store.set_channel('w2', 'random', 'C2')
      store.clear_channel_cache
      assert_nil store.get_channel_id('w1', 'general')
    end
  end

  def test_user_and_channel_cache_file_exists
    with_temp_config do
      store = Slk::Services::CacheStore.new
      refute store.user_cache_file_exists?('w1')
      refute store.channel_cache_file_exists?('w1')
      store.set_user('w1', 'U1', 'a', persist: true)
      store.set_channel('w1', 'general', 'C1')
      assert store.user_cache_file_exists?('w1')
      assert store.channel_cache_file_exists?('w1')
    end
  end

  def test_safely_delete_handles_permission_errors
    with_temp_config do |dir|
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      file = "#{cache_dir}/users-w1.json"
      File.write(file, 'bad json')

      warnings = []
      store = Slk::Services::CacheStore.new
      store.on_warning = ->(m) { warnings << m }

      FileUtils.stub(:rm, ->(_f) { raise Errno::EACCES, file }) do
        store.get_user('w1', 'U1')
      end

      assert(warnings.any? { |m| m.include?('Could not remove') })
    end
  end

  def test_populate_user_cache_returns_size
    with_temp_config do
      store = Slk::Services::CacheStore.new
      users = [
        Slk::Models::User.new(id: 'U1', name: 'a', real_name: 'Alice', display_name: 'al')
      ]
      assert_equal 1, store.populate_user_cache('w1', users)
    end
  end

  def test_save_user_cache_skips_when_empty
    with_temp_config do
      store = Slk::Services::CacheStore.new
      # Triggering save with no entries should not create file
      store.save_user_cache('w1')
      refute store.user_cache_file_exists?('w1')
    end
  end

  def test_save_channel_cache_skips_when_empty
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.send(:save_channel_cache, 'w1')
      refute store.channel_cache_file_exists?('w1')
    end
  end

  def test_save_subteam_cache_skips_when_empty
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.send(:save_subteam_cache, 'w1')
    end
  end

  def test_save_meta_cache_skips_when_empty
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.send(:save_meta_cache, 'w1')
    end
  end

  def test_user_cache_size_zero_for_new_workspace
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_equal 0, store.user_cache_size('new-ws')
    end
  end

  def test_channel_cache_size_zero_for_new_workspace
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_equal 0, store.channel_cache_size('new-ws')
    end
  end

  def test_log_cache_access_skipped_without_callback
    with_temp_config do
      store = Slk::Services::CacheStore.new
      # No callback set, should not error
      store.set_user('w1', 'U1', 'a')
      assert_equal 'a', store.get_user('w1', 'U1')
    end
  end

  def test_get_meta_returns_nil_for_unknown_key
    with_temp_config do
      store = Slk::Services::CacheStore.new
      assert_nil store.get_meta('w1', 'unknown')
    end
  end

  def test_set_meta_with_persist_false_does_not_write_file
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_meta('w1', 'k1', 'value', persist: false)
      assert_equal 'value', store.get_meta('w1', 'k1')
      paths = Slk::Support::XdgPaths.new
      refute File.exist?(paths.cache_file('meta-w1.json'))
    end
  end

  def test_get_meta_returns_nil_when_ttl_expired
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_meta('w1', 'k1', 'val', persist: false)
      # Force fetched_at to be old
      cache = store.instance_variable_get(:@meta_cache)
      cache['w1']['k1']['fetched_at'] = Time.now.to_i - 1000
      assert_nil store.get_meta('w1', 'k1', ttl: 100)
    end
  end

  def test_get_meta_returns_value_when_ttl_within
    with_temp_config do
      store = Slk::Services::CacheStore.new
      store.set_meta('w1', 'k1', 'val', persist: false)
      assert_equal 'val', store.get_meta('w1', 'k1', ttl: 100_000)
    end
  end

  def test_load_corrupt_user_cache_warns_and_rebuilds
    with_temp_config do
      paths = Slk::Support::XdgPaths.new
      paths.ensure_cache_dir
      File.write(paths.cache_file('users-bad.json'), 'not valid json{{')
      warnings = []
      store = Slk::Services::CacheStore.new
      store.on_warning = ->(msg) { warnings << msg }
      assert_nil store.get_user('bad', 'U1')
      assert(warnings.any? { |w| w.include?('corrupted') })
    end
  end

  def test_safely_delete_file_warns_on_eacces
    with_temp_config do
      store = Slk::Services::CacheStore.new
      warnings = []
      store.on_warning = ->(msg) { warnings << msg }
      FileUtils.stub(:rm, ->(_) { raise Errno::EACCES, 'denied' }) do
        store.send(:safely_delete_file, '/some/file')
      end
      assert(warnings.any? { |w| w.include?('Could not remove') })
    end
  end

  def test_safely_delete_file_no_warning_callback
    with_temp_config do
      store = Slk::Services::CacheStore.new
      FileUtils.stub(:rm, ->(_) { raise Errno::EACCES, 'denied' }) do
        # Should not raise, even without on_warning callback
        store.send(:safely_delete_file, '/some/file')
      end
    end
  end

  def test_load_corrupt_cache_without_warning_callback
    with_temp_config do
      paths = Slk::Support::XdgPaths.new
      paths.ensure_cache_dir
      File.write(paths.cache_file('users-bad2.json'), 'not valid{{{')
      store = Slk::Services::CacheStore.new # no on_warning
      assert_nil store.get_user('bad2', 'U1')
    end
  end

  def test_log_cache_access_emits_when_callback_set
    with_temp_config do
      store = Slk::Services::CacheStore.new
      events = []
      store.on_cache_access = ->(*args) { events << args }
      store.set_user('w1', 'U1', 'a')
      store.get_user('w1', 'U1')
      assert_equal 'user', events.first[0]
    end
  end

  # A cache is an optimisation. An unreadable file should cost speed, never
  # the command.
  def test_unreadable_cache_warns_and_carries_on
    skip 'chmod does not prevent reads on Windows' if Gem.win_platform?

    with_temp_config do |dir|
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      file = "#{cache_dir}/meta-workspace1.json"
      File.write(file, '{"k":{"value":1}}')
      File.chmod(0o000, file)

      warnings = []
      store = Slk::Services::CacheStore.new
      store.on_warning = ->(msg) { warnings << msg }

      assert_nil store.get_meta('workspace1', 'k')
      assert_match(/Meta cache unreadable/, warnings.first)
    ensure
      File.chmod(0o600, file)
    end
  end

  # Deleting it would need the same access we just failed to get, and the
  # file may not even be ours.
  def test_an_unreadable_cache_file_is_left_alone
    skip 'chmod does not prevent reads on Windows' if Gem.win_platform?

    with_temp_config do |dir|
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      file = "#{cache_dir}/meta-workspace1.json"
      File.write(file, '{"k":{"value":1}}')
      File.chmod(0o000, file)

      Slk::Services::CacheStore.new.get_meta('workspace1', 'k')

      assert_path_exists file
    ensure
      File.chmod(0o600, file)
    end
  end

  def test_clear_meta_cache_removes_the_file
    with_temp_config do |dir|
      store = Slk::Services::CacheStore.new
      store.set_meta('workspace1', 'k', 'v')
      file = "#{dir}/cache/slk/meta-workspace1.json"

      assert_path_exists file
      store.clear_meta_cache('workspace1')

      refute_path_exists file
      assert_nil Slk::Services::CacheStore.new.get_meta('workspace1', 'k')
    end
  end

  def test_clear_meta_cache_without_a_workspace_removes_every_file
    with_temp_config do |dir|
      store = Slk::Services::CacheStore.new
      store.set_meta('one', 'k', 'v')
      store.set_meta('two', 'k', 'v')
      store.clear_meta_cache

      assert_empty Dir.glob("#{dir}/cache/slk/meta-*.json")
    end
  end

  def test_load_user_cache_reads_utf8_under_us_ascii_locale
    with_temp_config do |dir|
      cache_dir = "#{dir}/cache/slk"
      FileUtils.mkdir_p(cache_dir)
      file = "#{cache_dir}/users-workspace1.json"
      File.write(file, JSON.generate('U123' => 'Renée Café'), encoding: Encoding::UTF_8)

      previous = Encoding.default_external
      Encoding.default_external = Encoding::US_ASCII
      begin
        store = Slk::Services::CacheStore.new
        assert_equal 'Renée Café', store.get_user('workspace1', 'U123')
      ensure
        Encoding.default_external = previous
      end
    end
  end
end
