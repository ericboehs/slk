# frozen_string_literal: true

module Slk
  module Services
    # Keep the pretty-printed document within the canvas budget without losing text.
    module WidgetMediaBudget
      MAX_BYTES = 240 * 1024

      private

      def trim_media(spec)
        return spec if JSON.pretty_generate(spec).bytesize <= MAX_BYTES

        spec.delete(:emoji)
        if trim_avatars(spec).positive?
          spec.delete(:workspaceIcon)
          warn 'Warning: thread widget exceeds 240 KB without media.' if JSON.pretty_generate(spec).bytesize > MAX_BYTES
        end
        spec
      end

      def trim_avatars(spec)
        excess = JSON.pretty_generate(spec).bytesize - MAX_BYTES
        spec[:messages].each do |row|
          break unless excess.positive?

          avatar = row.delete(:avatarData)
          # Each avatar occupies one indented line in output_json.
          excess -= "      \"avatarData\": #{avatar.to_json},\n".bytesize if avatar
        end
        excess
      end
    end

    # A self-contained, read-only Slack thread for a canvas renderer.
    class ThreadWidget
      include Support::UserResolver
      include WidgetMediaBudget

      attr_reader :runner

      def initialize(runner:, workspace:, channel:, domain:, media: true)
        @runner = runner
        @workspace = workspace
        @channel = channel
        @domain = domain
        @media = media
        @inline = EmojiInliner.new
        @avatars = {}
        @names = {}
      end

      def document(timestamp, &)
        rows = thread_rows(timestamp, &)
        spec = header(rows.first.fetch('ts')).merge(users: mentions(rows), messages: rows.map { |row| message(row) })
        spec.merge!(media) if @media
        trim_media(spec.compact)
      end

      private

      def thread_rows(timestamp)
        rows = yield timestamp
        parent = rows.dig(0, 'thread_ts')
        rows = yield parent if parent && parent != timestamp && rows.dig(0, 'ts') != parent
        raise ApiError.new('thread_not_found', code: :thread_not_found) if rows.empty?

        rows
      end

      def workspace = @workspace.name
      def cache_store = runner.cache_store
      def debug(message) = runner.output.debug(message)

      def header(parent)
        label = resolve_conversation_label(@workspace, @channel).sub(/\A[#@]/, '')
        direct = { op: 'slack.reply', workspace: workspace, channel: @channel, thread: parent }
        { type: 'slack-thread', workspace: workspace, channel: @channel, channelName: label,
          url: permalink(parent), reply: { direct: direct } }
      end

      def permalink(parent)
        domain = MetaCache.read(cache_store, workspace, 'team_domain') || team['domain']
        domain = @domain unless TriageDeck::DOMAIN_PATTERN.match?(domain.to_s)
        return unless TriageDeck::DOMAIN_PATTERN.match?(domain.to_s)

        "https://#{domain}.slack.com/archives/#{@channel}/p#{parent.delete('.')}"
      end

      def team
        @team ||= MetaCache.fetch(cache_store, workspace, 'widget_team', ttl: 86_400) do
          info = runner.team_api(workspace).info.fetch('team', {}).slice('id', 'domain', 'icon')
          MetaCache.write(cache_store, workspace, 'team_domain', info['domain'])
          info
        end
      rescue StandardError
        @team = {}
      end

      def mentions(rows)
        ids = rows.flat_map { |row| row['text'].to_s.scan(/<@([UW][A-Z0-9]+)(?:\|[^>]*)?>/).flatten }
        ids.uniq.first(100).to_h { |id| [id, user_name(id)] }
      end

      def user_name(id)
        @names[id] ||= lookup_user_name(@workspace, id) || id
      rescue StandardError
        @names[id] = id
      end

      def message(row)
        id = row['user'] || row['bot_id'] || row.dig('bot_profile', 'id')
        { name: author(row, id), userId: id, ts: row['ts'], text: @inline.replace(row['text'].to_s),
          avatarData: (@media && id ? avatar(id) : nil),
          reactions: Array(row['reactions']).map { |item| reaction(item) } }.compact
      end

      def author(row, id)
        row.dig('bot_profile', 'name') || row['username'] || (id && user_name(id)) || 'Unknown'
      end

      def reaction(item)
        active = !self_id.nil? && Array(item['users']).include?(self_id)
        { e: @inline.reaction(item['name']), n: item['count'], on: active }
      end

      def self_id
        return @self_id if defined?(@self_id)

        @self_id = MetaCache.fetch(cache_store, workspace, 'self_user_id') do
          runner.client_api(workspace).auth_test['user_id']
        end
      rescue StandardError
        @self_id = nil
      end

      def avatar(id) = @avatars.fetch(id) { @avatars[id] = fetch_avatar(id) }

      def fetch_avatar(id)
        cache = @avatar_cache ||= AvatarCache.new(api_client: runner.api_client)
        cache.data_uri(cache.fetch(@workspace, id))
      rescue StandardError
        nil
      end

      def media
        { theme: WorkspaceTheme.new.fetch(runner, workspace),
          workspaceIcon: WorkspaceIcon.new(api_client: runner.api_client).build(team), emoji: emoji }
      end

      def emoji
        return if @inline.names.empty?

        dir = runner.config.emoji_dir || Support::XdgPaths.new.cache_dir
        images = CustomEmojiData.new(dir, workspace, runner.emoji_api(workspace)).build(@inline.names)
        images unless images.empty?
      rescue StandardError
        nil
      end
    end
  end
end
