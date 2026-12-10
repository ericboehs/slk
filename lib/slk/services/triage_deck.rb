# frozen_string_literal: true

require 'digest'

module Slk
  module Services
    # Turns slk's unread data into the shared triage-deck widget spec: one item
    # per unread channel, DM, group DM and thread, newest first. Read-only, so
    # the only Slack calls are the ones the unread view already makes plus a
    # cached team.info for the permalink domain and the avatar cache.
    # rubocop:disable Metrics/ClassLength
    class TriageDeck
      include Support::UserResolver

      DEFAULT_LIMIT = 5
      BODY_MESSAGES = 5
      MAX_ITEMS = 25
      THREADS_LIMIT = 20
      MAX_SUMMARY = 280
      MAX_BODY = 8_000
      MAX_TITLE = 300
      MAX_FROM = 120
      MAX_AVATAR_DATA = 32_768
      ID_HEX = 12
      WORKSPACE_PATTERN = /\A[A-Za-z0-9 ._-]{1,40}\z/
      DOMAIN_PATTERN = /\A[A-Za-z0-9-]{1,63}\z/

      attr_reader :runner

      def initialize(runner:, limit: DEFAULT_LIMIT, on_debug: nil)
        @runner = runner
        @limit = limit.to_i.positive? ? limit.to_i : DEFAULT_LIMIT
        @on_debug = on_debug
        @domains = {}
      end

      # @param workspaces [Array<Models::Workspace>]
      # @param unread_data [Hash{String => Hash}] the unread command's fetch, by workspace name
      # @return [Hash] the widget spec, items newest first
      def document(workspaces, unread_data)
        entries = workspaces.flat_map { |workspace| entries_for(workspace, unread_data.fetch(workspace.name)) }
        { type: 'triage-deck', title: 'slk unread', items: ordered_items(entries) }
      end

      private

      def ordered_items(entries)
        entries.sort_by { |entry| -entry[:sort] }.first(MAX_ITEMS).map { |entry| entry[:item] }
      end

      def entries_for(workspace, data)
        channel_entries(workspace, data) + thread_entries(workspace)
      end

      def channel_entries(workspace, data)
        data[:unread_channels].map { |channel| channel_entry(workspace, channel) } +
          data[:unread_ims].map { |im| dm_entry(workspace, im) } +
          data[:unread_group_dms].map { |group| group_entry(workspace, group) }
      end

      def channel_entry(workspace, channel)
        conversation_entry(workspace, channel['id'], resolve_channel_label(workspace, channel['id']),
                           mention_badge(channel), channel['latest'])
      end

      def dm_entry(workspace, im_item)
        name = resolve_dm_user_name(workspace, im_item['id'], runner.conversations_api(workspace.name))
        conversation_entry(workspace, im_item['id'], name, 'DM', im_item['latest'])
      end

      def group_entry(workspace, group)
        conversation_entry(workspace, group['id'], group_dm_label.label(workspace, group['id']),
                           mention_badge(group), group['latest'])
      end

      def mention_badge(conversation)
        'Mention' if conversation['mention_count'].to_i.positive?
      end

      def conversation_entry(workspace, channel_id, label, badge, fallback_ts)
        messages = fetch_messages(workspace, channel_id)
        latest = messages.last || (fallback_ts ? { 'ts' => fallback_ts } : nil)
        { sort: sort_key(latest && latest['ts']),
          item: item(workspace, channel_id, label: label, badge: badge, messages: messages, latest: latest) }
      end

      def thread_entries(workspace)
        response = runner.threads_api(workspace.name).get_view(limit: THREADS_LIMIT)
        return [] unless response['ok']

        (response['threads'] || []).filter_map { |thread| thread_entry(workspace, thread) }
      rescue ApiError => e
        debug("Thread lookup failed for #{workspace.name}: #{e.message}")
        []
      end

      def thread_entry(workspace, thread)
        root = thread['root_msg'] || {}
        replies = thread['unread_replies'] || []
        channel_id = root['channel']
        return nil if replies.empty? || channel_id.nil?

        label = resolve_conversation_label(workspace, channel_id)
        latest = replies.last
        thread_ts = root['thread_ts'] || root['ts']
        { sort: sort_key(latest['ts']),
          item: item(workspace, channel_id, label: label, messages: [root] + replies, latest: latest,
                                            thread_ts: thread_ts) }
      end

      # rubocop:disable Metrics/ParameterLists
      def item(workspace, channel_id, label:, messages:, latest:, badge: nil, thread_ts: nil)
        record = base_item(workspace, channel_id, thread_ts ? "#{label} thread" : label, latest, thread_ts)
        add_author(record, workspace, latest)
        add_meta(record, workspace, latest, badge)
        add_content(record, workspace, messages, latest)
        add_url(record, workspace, channel_id, latest, thread_ts)
        add_conversation(record, workspace, channel_id, label, thread_ts)
        record.compact
      end
      # rubocop:enable Metrics/ParameterLists

      def add_meta(record, workspace, latest, badge)
        record[:at] = latest['ts'] if latest && latest['ts']
        record[:workspace] = workspace_label(workspace)
        record[:badge] = badge if badge
      end

      def add_conversation(record, workspace, channel_id, label, thread_ts)
        record[:actions] = actions(workspace, channel_id, label, thread_ts)
        record[:reply] = reply(workspace, channel_id, label, thread_ts)
      end

      def base_item(workspace, channel_id, title, latest, thread_ts)
        { id: deck_id(workspace, channel_id, thread_ts || (latest && latest['ts'])),
          source: 'slack',
          title: one_line(title, MAX_TITLE),
          unread: true }
      end

      def add_author(record, workspace, latest)
        return unless latest

        user_id = latest['user'] || latest['bot_id']
        record[:from] = one_line(author_name(latest, workspace), MAX_FROM)
        record[:userId] = user_id if user_id
        avatar = avatar_data(workspace, user_id)
        record[:avatarData] = avatar if avatar
      end

      # The resolver falls back to the raw user id for anyone it has never
      # cached, which is exactly who an unread deck is full of.
      def author_name(message, workspace)
        name = extract_user_from_message(message, workspace)
        user_id = message['user'] || message['bot_id']
        return name unless user_id && name == user_id

        lookup_user_name(workspace, user_id) || name
      end

      def add_content(record, workspace, messages, latest)
        summary = latest ? one_line(plain_text(workspace, message_text(latest)), MAX_SUMMARY) : ''
        record[:summary] = summary unless summary.empty?
        body = body_text(workspace, messages)
        record[:body] = body unless body.empty?
      end

      def add_url(record, workspace, channel_id, latest, thread_ts)
        url = permalink(workspace, channel_id, latest && latest['ts'], thread_ts)
        record[:url] = url if url
      end

      def body_text(workspace, messages)
        lines = messages.last(BODY_MESSAGES).filter_map { |message| body_line(workspace, message) }
        text = lines.join("\n")
        text.length > MAX_BODY ? text[-MAX_BODY, MAX_BODY] : text
      end

      def body_line(workspace, message)
        text = one_line(plain_text(workspace, message_text(message)), MAX_BODY)
        return nil if text.empty?

        "#{one_line(author_name(message, workspace), MAX_FROM)}: #{text}"
      end

      def plain_text(workspace, text)
        value = text.to_s
        return '' if value.empty?

        runner.text_processor.process(value, workspace).to_s.strip
      end

      def message_text(message)
        Models::Message.extract_message_text(message)
      end

      def actions(workspace, channel_id, label, thread_ts)
        [{ label: 'Mark read',
           direct: { op: 'slack.read', workspace: workspace.name, channel: channel_id } },
         { label: 'Draft reply', prompt: draft_prompt(workspace, channel_id, label, thread_ts) }]
      end

      def reply(workspace, channel_id, label, thread_ts)
        { placeholder: one_line("Reply in #{label}", 80),
          draftPrompt: draft_prompt(workspace, channel_id, label, thread_ts),
          sendPrompt: send_prompt(workspace, channel_id, label, thread_ts) }
      end

      def draft_prompt(workspace, channel_id, label, thread_ts)
        "Draft a reply via slk in #{label} (#{channel_id}, workspace #{workspace.name})" \
          "#{thread_part(thread_ts)}."
      end

      def send_prompt(workspace, channel_id, label, thread_ts)
        "Send the typed text as a reply via slk in #{label} (#{channel_id}, workspace #{workspace.name})" \
          "#{thread_part(thread_ts)}."
      end

      def thread_part(thread_ts)
        thread_ts ? ", thread #{thread_ts}" : ''
      end

      def permalink(workspace, channel_id, timestamp, thread_ts)
        domain = team_domain(workspace)
        return nil unless domain && timestamp

        url = "https://#{domain}.slack.com/archives/#{channel_id}/p#{timestamp.delete('.')}"
        thread_ts ? "#{url}?thread_ts=#{thread_ts}" : url
      end

      def team_domain(workspace)
        return @domains[workspace.name] if @domains.key?(workspace.name)

        @domains[workspace.name] = resolve_team_domain(workspace)
      end

      def resolve_team_domain(workspace)
        cached = cache_store.get_meta(workspace.name, 'team_domain')
        return cached if cached.to_s.match?(DOMAIN_PATTERN)

        fetch_team_domain(workspace)
      rescue ApiError => e
        debug("team.info lookup failed for #{workspace.name}: #{e.message}")
        nil
      end

      def fetch_team_domain(workspace)
        domain = runner.team_api(workspace.name).info.dig('team', 'domain').to_s
        return nil unless domain.match?(DOMAIN_PATTERN)

        cache_store.set_meta(workspace.name, 'team_domain', domain)
        domain
      end

      def fetch_messages(workspace, channel_id)
        history = runner.conversations_api(workspace.name).history(channel: channel_id, limit: @limit)
        (history['messages'] || []).reverse
      rescue ApiError => e
        debug("Could not fetch messages for #{channel_id}: #{e.message}")
        []
      end

      def avatar_data(workspace, user_id)
        return nil if user_id.to_s.empty?

        uri = avatar_cache.data_uri(avatar_cache.fetch(workspace, user_id))
        uri if uri && uri.length <= MAX_AVATAR_DATA
      rescue StandardError => e
        debug("Avatar lookup failed for #{user_id}: #{e.message}")
        nil
      end

      def avatar_cache
        @avatar_cache ||= Services::AvatarCache.new(api_client: runner.api_client,
                                                    on_debug: ->(message) { debug(message) })
      end

      def workspace_label(workspace)
        workspace.name if workspace.name.to_s.match?(WORKSPACE_PATTERN)
      end

      def deck_id(workspace, channel_id, timestamp)
        digest = Digest::SHA256.hexdigest([workspace.name, channel_id, timestamp.to_s].join("\u0000"))
        "slack-#{digest[0, ID_HEX]}"
      end

      def sort_key(timestamp)
        Float(timestamp.to_s)
      rescue ArgumentError, TypeError
        0.0
      end

      def one_line(text, max)
        value = text.to_s.gsub(/\s+/, ' ').strip
        value.length > max ? value[0, max] : value
      end

      def cache_store = runner.cache_store

      def debug(message)
        @on_debug&.call(message)
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
