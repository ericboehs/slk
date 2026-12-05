# frozen_string_literal: true

module Slk
  module Services
    # Persistent cache for user names, channel names, and subteams
    # rubocop:disable Metrics/ClassLength
    class CacheStore
      attr_accessor :on_warning, :on_cache_access

      def initialize(paths: nil)
        @paths = paths || Support::XdgPaths.new
        @user_cache = {}
        @channel_cache = {}
        @subteam_cache = {}
        @meta_cache = {}
        @on_warning = nil
        @on_cache_access = nil
      end

      # Workspace metadata cache (auth.test user_id, team.info team_id,
      # team.profile.get schema). One JSON file per workspace; entries can
      # carry an optional fetched_at epoch for TTL checks.
      def get_meta(workspace_name, key, ttl: nil)
        load_meta_cache(workspace_name)
        entry = @meta_cache[workspace_name][key]
        return nil unless entry
        return nil if ttl && entry['fetched_at'] && Time.now.to_i - entry['fetched_at'] > ttl

        log_cache_access('meta', workspace_name, key, entry['value'])
        entry['value']
      end

      def set_meta(workspace_name, key, value, persist: true)
        load_meta_cache(workspace_name)
        @meta_cache[workspace_name] ||= {}
        @meta_cache[workspace_name][key] = { 'value' => value, 'fetched_at' => Time.now.to_i }
        save_meta_cache(workspace_name) if persist
        value
      end

      def each_meta(workspace_name)
        load_meta_cache(workspace_name)
        (@meta_cache[workspace_name] || {}).each
      end

      # User cache methods
      def get_user(workspace_name, user_id)
        load_user_cache(workspace_name)
        result = @user_cache.dig(workspace_name, user_id)
        log_cache_access('user', workspace_name, user_id, result)
        result
      end

      def get_user_id_by_name(workspace_name, name)
        load_user_cache(workspace_name)
        cache = @user_cache[workspace_name] || {}
        # Reverse lookup: find user_id where display_name matches
        result = cache.find { |_id, display_name| display_name == name }&.first
        log_cache_access('user_by_name', workspace_name, name, result)
        result
      end

      def set_user(workspace_name, user_id, display_name, persist: false)
        load_user_cache(workspace_name)
        @user_cache[workspace_name] ||= {}
        @user_cache[workspace_name][user_id] = display_name
        save_user_cache(workspace_name) if persist
      end

      def user_cached?(workspace_name, user_id)
        load_user_cache(workspace_name)
        @user_cache.dig(workspace_name, user_id) != nil
      end

      def save_user_cache(workspace_name)
        return if @user_cache[workspace_name].nil? || @user_cache[workspace_name].empty?

        @paths.ensure_cache_dir
        file = user_cache_file(workspace_name)
        File.write(file, JSON.pretty_generate(@user_cache[workspace_name]), encoding: Encoding::UTF_8)
      end

      def populate_user_cache(workspace_name, users)
        @user_cache[workspace_name] = {}

        users.each do |user|
          @user_cache[workspace_name][user.id] = user.best_name
        end

        save_user_cache(workspace_name)
        @user_cache[workspace_name].size
      end

      def clear_user_cache(workspace_name = nil)
        if workspace_name
          @user_cache.delete(workspace_name)
          file = user_cache_file(workspace_name)
          FileUtils.rm_f(file)
        else
          @user_cache.clear
          Dir.glob(@paths.cache_file('users-*.json')).each { |f| File.delete(f) }
        end
      end

      # Channel cache methods
      def get_channel_id(workspace_name, channel_name)
        load_channel_cache(workspace_name)
        result = @channel_cache.dig(workspace_name, channel_name)
        log_cache_access('channel_id', workspace_name, channel_name, result)
        result
      end

      # Group DM mpdm-* slugs are never returned (older versions cached them),
      # so callers fall through to a real label.
      def get_channel_name(workspace_name, channel_id)
        load_channel_cache(workspace_name)
        cache = @channel_cache[workspace_name] || {}
        result = cache.find { |name, id| id == channel_id && !group_dm_slug?(name) }&.first
        log_cache_access('channel_name', workspace_name, channel_id, result)
        result
      end

      # Refuses group DM mpdm-* slugs: they are Slack's internal names, not
      # what people type or see. Writing drops any slugs cached before this.
      def set_channel(workspace_name, channel_name, channel_id)
        return if group_dm_slug?(channel_name)

        load_channel_cache(workspace_name)
        @channel_cache[workspace_name].reject! { |name, _id| group_dm_slug?(name) }
        @channel_cache[workspace_name][channel_name] = channel_id
        save_channel_cache(workspace_name)
      end

      def clear_channel_cache(workspace_name = nil)
        if workspace_name
          @channel_cache.delete(workspace_name)
          file = channel_cache_file(workspace_name)
          FileUtils.rm_f(file)
        else
          @channel_cache.clear
          Dir.glob(@paths.cache_file('channels-*.json')).each { |f| File.delete(f) }
        end
      end

      # The meta cache holds everything that is neither a user nor a channel:
      # start dates, the deactivation roster, resolved profiles. "Clear all
      # caches" was not telling the truth while this was left behind.
      def clear_meta_cache(workspace_name = nil)
        if workspace_name
          @meta_cache.delete(workspace_name)
          FileUtils.rm_f(meta_cache_file(workspace_name))
        else
          @meta_cache.clear
          Dir.glob(@paths.cache_file('meta-*.json')).each { |f| FileUtils.rm_f(f) }
        end
      end

      # Subteam cache methods
      def get_subteam(workspace_name, subteam_id)
        load_subteam_cache(workspace_name)
        result = @subteam_cache.dig(workspace_name, subteam_id)
        log_cache_access('subteam', workspace_name, subteam_id, result)
        result
      end

      def set_subteam(workspace_name, subteam_id, handle)
        load_subteam_cache(workspace_name)
        @subteam_cache[workspace_name] ||= {}
        @subteam_cache[workspace_name][subteam_id] = handle
        save_subteam_cache(workspace_name)
      end

      # Cache status
      def user_cache_size(workspace_name)
        load_user_cache(workspace_name)
        @user_cache[workspace_name].size
      end

      def channel_cache_size(workspace_name)
        load_channel_cache(workspace_name)
        @channel_cache[workspace_name].size
      end

      def user_cache_file_exists?(workspace_name)
        File.exist?(user_cache_file(workspace_name))
      end

      def channel_cache_file_exists?(workspace_name)
        File.exist?(channel_cache_file(workspace_name))
      end

      private

      def group_dm_slug?(name)
        name.to_s.match?(Support::GroupDmName::SLUG)
      end

      def load_user_cache(workspace_name)
        return if @user_cache.key?(workspace_name)

        @user_cache[workspace_name] = load_cache_file(user_cache_file(workspace_name), 'User', workspace_name)
      end

      def load_channel_cache(workspace_name)
        return if @channel_cache.key?(workspace_name)

        @channel_cache[workspace_name] = load_cache_file(channel_cache_file(workspace_name), 'Channel', workspace_name)
      end

      def load_subteam_cache(workspace_name)
        return if @subteam_cache.key?(workspace_name)

        @subteam_cache[workspace_name] = load_cache_file(subteam_cache_file(workspace_name), 'Subteam', workspace_name)
      end

      # Load and parse a JSON cache file, returning empty hash if missing.
      # Corrupted files are deleted and rebuilt on next access.
      def load_cache_file(file, cache_type, workspace_name)
        return {} unless File.exist?(file)

        JSON.parse(File.read(file, encoding: Encoding::UTF_8))
      rescue JSON::ParserError, Encoding::InvalidByteSequenceError => e
        @on_warning&.call("#{cache_type} cache corrupted for #{workspace_name}: #{e.message}. Cache will be rebuilt.")
        safely_delete_file(file)
        {}
      rescue SystemCallError, IOError => e
        # An unreadable cache file is the same situation as a corrupt one:
        # carry on without it. Not deleted, because a file we cannot read is
        # one we probably cannot remove either, and it may not be ours.
        @on_warning&.call("#{cache_type} cache unreadable for #{workspace_name}: #{e.message}. Continuing without it.")
        {}
      end

      def safely_delete_file(file)
        FileUtils.rm(file)
      rescue Errno::EACCES, Errno::EPERM, Errno::EROFS => e
        @on_warning&.call("Could not remove corrupted cache file: #{e.message}")
      end

      def save_channel_cache(workspace_name)
        return if @channel_cache[workspace_name].nil? || @channel_cache[workspace_name].empty?

        @paths.ensure_cache_dir
        file = channel_cache_file(workspace_name)
        File.write(file, JSON.pretty_generate(@channel_cache[workspace_name]), encoding: Encoding::UTF_8)
      end

      def user_cache_file(workspace_name)
        @paths.cache_file("users-#{workspace_name}.json")
      end

      def channel_cache_file(workspace_name)
        @paths.cache_file("channels-#{workspace_name}.json")
      end

      def save_subteam_cache(workspace_name)
        return if @subteam_cache[workspace_name].nil? || @subteam_cache[workspace_name].empty?

        @paths.ensure_cache_dir
        file = subteam_cache_file(workspace_name)
        File.write(file, JSON.pretty_generate(@subteam_cache[workspace_name]), encoding: Encoding::UTF_8)
      end

      def subteam_cache_file(workspace_name)
        @paths.cache_file("subteams-#{workspace_name}.json")
      end

      def meta_cache_file(workspace_name)
        @paths.cache_file("meta-#{workspace_name}.json")
      end

      def load_meta_cache(workspace_name)
        return if @meta_cache.key?(workspace_name)

        @meta_cache[workspace_name] = load_cache_file(meta_cache_file(workspace_name), 'Meta', workspace_name)
      end

      def save_meta_cache(workspace_name)
        return if @meta_cache[workspace_name].nil? || @meta_cache[workspace_name].empty?

        @paths.ensure_cache_dir
        File.write(meta_cache_file(workspace_name), JSON.pretty_generate(@meta_cache[workspace_name]),
                   encoding: Encoding::UTF_8)
      end

      def log_cache_access(type, workspace, key, result)
        return unless @on_cache_access

        hit = !result.nil?
        @on_cache_access.call(type, workspace, key, hit, result)
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
