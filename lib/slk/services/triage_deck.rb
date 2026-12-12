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
      MAX_PLACEHOLDER = 80
      ID_HEX = 12
      WORKSPACE_PATTERN = /\A[A-Za-z0-9 ._-]{1,40}\z/
      DOMAIN_PATTERN = /\A[A-Za-z0-9-]{1,63}\z/
      CHANNEL_ID_PATTERN = /\A[CDG][A-Z0-9]{6,20}\z/
      TS_PATTERN = Support::SlackIds::TS
      LABEL_UNSAFE = /["\\(){}\[\]\p{Pi}\p{Pf}\u201C\u201D]/
      LABEL_DM_SIGIL = /\A@/

      attr_reader :runner

      def initialize(runner:, limit: DEFAULT_LIMIT, on_debug: nil)
        @runner = runner
        @limit = limit.to_i.positive? ? limit.to_i : DEFAULT_LIMIT
        @on_debug = on_debug
        @domains = {}
        @names = {}
        @avatars = {}
      end

      # @param workspaces [Array<Models::Workspace>]
      # @param unread_data [Hash{String => Hash}] the unread command's fetch, by workspace name
      # @return [Hash] the widget spec, items newest first
      def document(workspaces, unread_data)
        candidates = workspaces.flat_map { |workspace| candidates_for(workspace, unread_data.fetch(workspace.name)) }
        { type: 'triage-deck', title: 'slk unread', items: newest(candidates) }
      end

      private

      def newest(candidates)
        kept, dropped = candidates.partition { |candidate| promptable?(candidate) }
        log_dropped(dropped)
        kept.sort_by { |candidate| -candidate[:sort] }.first(MAX_ITEMS).map { |entry| entry_for(entry) }
      end

      # A dropped candidate leaves no other trace, so say how many of each kind
      # went missing. Only the kind and the count: the value that failed the
      # shape check is exactly the untrusted string, so it never reaches a log.
      def log_dropped(dropped)
        dropped.group_by { |candidate| candidate[:kind] }.each do |kind, group|
          noun = group.size == 1 ? 'candidate' : 'candidates'
          debug("deck: dropped #{group.size} #{kind} #{noun} with unexpected id shape")
        end
      end

      # The channel id and thread ts go into prompts and actions as written, so an item whose ids
      # aren't Slack-shaped is dropped instead of carried (the workspace name is the user's own)
      def promptable?(candidate)
        return false unless candidate[:channel_id].to_s.match?(CHANNEL_ID_PATTERN)
        return true unless candidate[:kind] == :thread

        root = candidate[:root]
        (root['thread_ts'] || root['ts']).to_s.match?(TS_PATTERN)
      end

      def candidates_for(workspace, data)
        data[:unread_channels].map do |channel|
          conversation_candidate(workspace, channel, :channel, channel['latest'])
        end + data[:unread_ims].map do |im|
          conversation_candidate(workspace, im, :dm, im['latest'])
        end + data[:unread_group_dms].map do |group|
          conversation_candidate(workspace, group, :group, group['latest'])
        end + thread_candidates(workspace)
      end

      def conversation_candidate(workspace, conversation, kind, latest)
        { workspace: workspace, channel_id: conversation['id'], kind: kind,
          conversation: conversation, sort: sort_key(latest) }
      end

      def thread_candidates(workspace)
        response = runner.threads_api(workspace.name).get_view(limit: THREADS_LIMIT)
        return [] unless response['ok']

        (response['threads'] || []).filter_map { |thread| thread_candidate(workspace, thread) }
      rescue ApiError => e
        debug("Thread lookup failed for #{workspace.name}: #{e.message}")
        []
      end

      def thread_candidate(workspace, thread)
        root = thread['root_msg'] || {}
        replies = thread['unread_replies'] || []
        return nil if replies.empty? || root['channel'].nil?

        { workspace: workspace, channel_id: root['channel'], kind: :thread, root: root, replies: replies,
          sort: sort_key(replies.last['ts']) }
      end

      def entry_for(candidate)
        case candidate[:kind]
        when :dm then dm_entry(candidate)
        when :group then group_entry(candidate)
        when :thread then thread_entry(candidate)
        else channel_entry(candidate)
        end
      end

      def channel_entry(candidate)
        workspace = candidate[:workspace]
        channel_id = candidate[:channel_id]
        conversation_entry(workspace, channel_id, resolve_channel_label(workspace, channel_id),
                           mention_badge(candidate[:conversation]), candidate[:conversation]['latest'])
      end

      def dm_entry(candidate)
        workspace = candidate[:workspace]
        channel_id = candidate[:channel_id]
        name = resolve_dm_user_name(workspace, channel_id, runner.conversations_api(workspace.name))
        conversation_entry(workspace, channel_id, name, 'DM', candidate[:conversation]['latest'])
      end

      def group_entry(candidate)
        workspace = candidate[:workspace]
        channel_id = candidate[:channel_id]
        conversation_entry(workspace, channel_id, group_dm_label.label(workspace, channel_id),
                           mention_badge(candidate[:conversation]), candidate[:conversation]['latest'])
      end

      def mention_badge(conversation)
        'Mention' if conversation['mention_count'].to_i.positive?
      end

      def conversation_entry(workspace, channel_id, label, badge, fallback_ts)
        messages = fetch_messages(workspace, channel_id)
        latest = messages.last || (fallback_ts ? { 'ts' => fallback_ts } : nil)
        item(workspace, channel_id, label: label, badge: badge, messages: messages, latest: latest)
      end

      def thread_entry(candidate)
        workspace = candidate[:workspace]
        channel_id = candidate[:channel_id]
        root = candidate[:root]
        replies = candidate[:replies]
        item(workspace, channel_id,
             label: resolve_conversation_label(workspace, channel_id),
             messages: [root] + replies, latest: replies.last,
             thread_ts: root['thread_ts'] || root['ts'])
      end

      # rubocop:disable Metrics/ParameterLists
      def item(workspace, channel_id, label:, messages:, latest:, badge: nil, thread_ts: nil)
        record = base_item(workspace, channel_id, title_for(label, thread_ts), latest, thread_ts)
        add_author(record, workspace, latest)
        add_meta(record, workspace, latest, badge)
        add_content(record, workspace, messages, latest)
        add_url(record, workspace, channel_id, latest, thread_ts)
        add_conversation(record, workspace, channel_id, label, thread_ts)
        record.compact
      end
      # rubocop:enable Metrics/ParameterLists

      def add_meta(record, workspace, latest, badge)
        record[:at] = latest['ts'] if latest && latest['ts'].to_s.match?(TS_PATTERN)
        record[:workspace] = workspace_label(workspace)
        record[:badge] = badge if badge
      end

      def add_conversation(record, workspace, channel_id, label, thread_ts)
        record[:actions] = actions(workspace, channel_id, thread_ts)
        record[:reply] = reply(workspace, channel_id, label, thread_ts)
      end

      def base_item(workspace, channel_id, title, latest, thread_ts)
        { id: deck_id(workspace, channel_id, thread_ts || (latest && latest['ts'])),
          source: 'slack',
          title: one_line(title, MAX_TITLE),
          unread: true }
      end

      # A thread in a DM reads as "Ada Lovelace thread", the same person the DM
      # item is titled, not the "@Ada Lovelace" the label resolver formats. A
      # channel thread keeps its #, which the spec's title wants.
      def title_for(label, thread_ts)
        text = one_line(label, MAX_TITLE)
        thread_ts ? "#{text.sub(LABEL_DM_SIGIL, '')} thread" : text
      end

      def add_author(record, workspace, latest)
        return unless latest

        record[:from] = one_line(author_name(latest, workspace), MAX_FROM)
        return if bot_author?(latest)

        user_id = latest['user']
        record[:userId] = user_id if user_id
        avatar = avatar_data(workspace, user_id)
        record[:avatarData] = avatar if avatar
      end

      # A bot's own profile already carries the name to show, and neither its
      # avatar nor its id is something a triage card can use.
      def bot_author?(message)
        return true if message['bot_profile'].is_a?(Hash)

        author_id(message).to_s.start_with?('B')
      end

      def author_id(message)
        message['user'] || message['bot_id']
      end

      # The resolver falls back to the raw user id for anyone it has never
      # cached, which is exactly who an unread deck is full of.
      def author_name(message, workspace)
        bot = message['bot_profile']
        return bot['name'].to_s if bot.is_a?(Hash) && !bot['name'].to_s.empty?

        name = extract_user_from_message(message, workspace)
        user_id = author_id(message)
        return name unless user_id && name == user_id

        user_name(workspace, user_id) || name
      end

      def user_name(workspace, user_id)
        memo(@names, [workspace.name, user_id]) { lookup_user_name(workspace, user_id) }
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

      def actions(workspace, channel_id, thread_ts)
        draft = { label: 'Draft reply', prompt: draft_prompt(workspace, channel_id, thread_ts) }
        return [draft] if thread_ts

        [{ label: 'Mark read',
           direct: { op: 'slack.read', workspace: workspace.name, channel: channel_id } }, draft]
      end

      def reply(workspace, channel_id, label, thread_ts)
        { placeholder: one_line("Reply in #{clean_label(label)}", MAX_PLACEHOLDER),
          draftPrompt: draft_prompt(workspace, channel_id, thread_ts),
          sendPrompt: send_prompt(workspace, channel_id, thread_ts) }
      end

      def draft_prompt(workspace, channel_id, thread_ts)
        "Draft a reply via slk to #{target(workspace, channel_id, thread_ts)}."
      end

      def send_prompt(workspace, channel_id, thread_ts)
        "Send the typed text as a reply via slk to #{target(workspace, channel_id, thread_ts)}."
      end

      def target(workspace, channel_id, thread_ts)
        "channel #{channel_id} in workspace #{workspace.name}#{thread_part(thread_ts)}"
      end

      def clean_label(label)
        label.to_s.gsub(LABEL_UNSAFE, '')
      end

      def thread_part(thread_ts)
        thread_ts ? ", thread #{thread_ts}" : ''
      end

      def permalink(workspace, channel_id, timestamp, thread_ts)
        domain = team_domain(workspace)
        return nil unless domain && timestamp.to_s.match?(TS_PATTERN)
        return nil unless thread_ts.nil? || thread_ts.to_s.match?(TS_PATTERN)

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

        memo(@avatars, [workspace.name, user_id]) do
          uri = avatar_cache.data_uri(avatar_cache.fetch(workspace, user_id))
          uri if uri && uri.length <= MAX_AVATAR_DATA
        rescue StandardError => e
          debug("Avatar lookup failed for #{user_id}: #{e.message}")
          nil
        end
      end

      # Remembers a miss too, so one run asks Slack about a user once no matter
      # how many unread conversations that user appears in.
      def memo(table, key)
        table.fetch(key) { table[key] = yield }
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
        value = text.to_s.gsub(/[[:space:]\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+/, ' ').strip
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
