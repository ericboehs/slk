# frozen_string_literal: true

require_relative '../support/help_formatter'

module Slk
  module Commands
    # Views and manages unread messages across workspaces
    # rubocop:disable Metrics/ClassLength
    class Unread < Base
      include Support::UserResolver

      def execute
        result = validate_options
        return result if result

        dispatch_action
      rescue ApiError => e
        error("Failed: #{e.message}")
        1
      end

      private

      def dispatch_action
        case positional_args
        in ['clear', *rest] then @options[:deck] ? deck_refuses_clear : clear_unread(rest.first)
        in [] then show_unread
        else unknown_action
        end
      end

      def deck_refuses_clear
        error('--deck is read-only and cannot be combined with clear.')
      end

      def unknown_action
        error("Unknown action: #{positional_args.first}")
        1
      end

      protected

      def default_options
        super.merge(
          all: true, # Default to all workspaces
          muted: false,
          limit: 10
        )
      end

      def handle_option(arg, args, remaining)
        case arg
        when '--muted'
          @options[:muted] = true
        when '--deck'
          @options[:deck] = true
        when '-n', '--limit'
          apply_limit(args)
        else
          super
        end
      end

      def apply_limit(args)
        @options[:limit] = args.shift.to_i
        @options[:limit_set] = true
      end

      def help_text
        help = Support::HelpFormatter.new('slk unread [action] [options]')
        help.description('View unread messages, or print a triage deck for an agent (all workspaces by default).')
        add_actions_section(help)
        add_options_section(help)
        add_examples_section(help)
        help.render
      end

      def add_actions_section(help)
        help.section('ACTIONS') do |s|
          s.action('(none)', 'Show unread messages')
          s.action('clear', 'Mark all as read')
          s.action('clear #channel', 'Mark specific channel as read')
        end
      end

      def add_options_section(help)
        help.section('OPTIONS') do |s|
          add_core_options(s)
          add_formatting_options(s)
        end
      end

      def add_examples_section(help)
        help.section('EXAMPLES') do |s|
          s.example('slk unread --deck', 'Triage-deck JSON: one item per unread (read-only)')
          s.example('slk unread --deck -w acme -n 3', 'One workspace, three messages per conversation')
        end
      end

      def add_core_options(section)
        section.option('-n, --limit N', 'Messages per channel (default: 10; --deck: 1-5)')
        section.option('--deck', 'Print the triage-deck widget JSON (read-only)')
        section.option('--muted', 'Include/clear muted channels')
        section.option('-w, --workspace', 'Limit to specific workspace')
        section.option('--json', 'Output as JSON')
        section.option('-q, --quiet', 'Suppress output')
      end

      def add_formatting_options(section)
        section.option('--no-emoji', 'Show :emoji: codes instead of unicode')
        section.option('--no-reactions', 'Hide reactions')
        section.option('--reaction-names', 'Show reactions with user names')
        section.option('--reaction-timestamps', 'Show when each person reacted')
      end

      private

      # Unread defaults to every workspace, but -w names one: let it win, or
      # `slk unread -w acme` quietly reports on all of them.
      def target_workspaces
        return [runner.workspace(@options[:workspace])] if @options[:workspace]

        super
      end

      def show_unread
        return show_deck if @options[:deck]
        return show_unread_json if @options[:json]

        workspaces = target_workspaces
        workspaces.each do |workspace|
          puts output.bold(workspace.name) if workspaces.size > 1
          display_unread(workspace, fetch_unread_data(workspace))
        end

        0
      end

      # Exactly one JSON document: one workspace prints its {channels, dms}
      # alone; several are keyed by workspace name. No name headers, so the
      # output pipes straight into jq.
      def show_unread_json
        workspaces = target_workspaces
        documents = workspaces.to_h do |workspace|
          [workspace.name, unread_json(workspace, fetch_unread_data(workspace))]
        end
        output_json(workspaces.size == 1 ? documents.values.first : documents)
        0
      end

      # One JSON document for a triage agent to post as is: one item per
      # unread channel, DM, group DM and thread, newest first. Read-only, so it
      # never touches the mark endpoints.
      def show_deck
        workspaces = target_workspaces
        data = workspaces.to_h { |workspace| [workspace.name, fetch_unread_data(workspace)] }
        deck = Services::TriageDeck.new(runner: runner, limit: deck_limit, on_debug: ->(message) { debug(message) })
        output_json(deck.document(workspaces, data))
        0
      end

      def deck_limit
        return Services::TriageDeck::DEFAULT_LIMIT unless @options[:limit_set]

        @options[:limit].clamp(1, Services::TriageDeck::BODY_MESSAGES)
      end

      def fetch_unread_data(workspace)
        counts = runner.client_api(workspace.name).counts
        muted_ids = fetch_muted_ids(workspace)

        {
          unread_ims: filter_unread_ims(counts['ims'] || []),
          unread_group_dms: filter_unread_channels(counts['mpims'] || [], muted_ids),
          unread_channels: filter_unread_channels(counts['channels'] || [], muted_ids),
          threads: counts['threads'] || {},
          activity: counts['activity_v2'] || {}
        }
      end

      def fetch_muted_ids(workspace)
        @options[:muted] ? [] : runner.users_api(workspace.name).muted_channels
      end

      def filter_unread_ims(ims)
        ims.select { |i| i['has_unreads'] }
      end

      def filter_unread_channels(channels, muted_ids)
        channels
          .select { |c| c['has_unreads'] || (c['mention_count'] || 0).positive? }
          .reject { |c| muted_ids.include?(c['id']) }
      end

      def unread_json(workspace, data)
        {
          channels: data[:unread_channels].map { |c| format_channel_json(workspace, c) },
          dms: data[:unread_ims].map { |i| format_dm_json(workspace, i) },
          group_dms: data[:unread_group_dms].map { |g| format_group_dm_json(workspace, g) },
          threads: threads_json(data[:threads]),
          activity: activity_json(data[:activity])
        }
      end

      def threads_json(threads)
        { unread: threads['has_unreads'] == true, mentions: threads['mention_count'].to_i }
      end

      # Only the kinds with a count, so a poller can diff it cheaply
      def activity_json(activity)
        activity.select { |_kind, count| count.is_a?(Integer) && count.positive? }
      end

      def format_group_dm_json(workspace, group_dm)
        { id: group_dm['id'], mentions: group_dm['mention_count'],
          label: group_dm_label.label(workspace, group_dm['id']), **read_marks(group_dm) }
      end

      # The newest message's ts and the read marker, so a poller can tell a new message at the same count
      def read_marks(item)
        { latest: item['latest'], last_read: item['last_read'] }.select { |_key, ts| ts.is_a?(String) && !ts.empty? }
      end

      def format_channel_json(workspace, channel)
        channel_hash = { id: channel['id'], mentions: channel['mention_count'], **read_marks(channel) }
        channel_name = unread_channel_name(workspace, channel['id'])
        channel_hash[:name] = channel_name if channel_name
        channel_hash
      end

      # The cached name, or conversations.info when the cache has never seen
      # the channel (one the user was added to but slk has not listed since);
      # resolve_channel_label caches what it finds, so the lookup happens once.
      # nil when the lookup fails too, so callers can fall back to the ID.
      def unread_channel_name(workspace, channel_id)
        label = resolve_channel_label(workspace, channel_id)
        label == "##{channel_id}" ? nil : label.delete_prefix('#')
      end

      def format_dm_json(workspace, dm_item)
        dm_hash = { id: dm_item['id'], mentions: dm_item['mention_count'], **read_marks(dm_item) }
        user_id = dm_item['user_id'] || dm_item['user']
        if user_id
          user_name = cache_store.get_user(workspace.name, user_id)
          dm_hash[:user_name] = user_name if user_name
        end
        dm_hash
      end

      def display_unread(workspace, data)
        conversations_api = runner.conversations_api(workspace.name)
        formatter = runner.message_formatter

        display_unread_dms(workspace, data[:unread_ims], conversations_api, formatter)
        display_unread_group_dms(workspace, data[:unread_group_dms], conversations_api, formatter)
        display_unread_channels(workspace, data, conversations_api, formatter)
        show_threads(workspace, formatter)
      end

      def display_unread_dms(workspace, unread_ims, conversations_api, formatter)
        unread_ims.each do |im|
          user_name = resolve_dm_user_name(workspace, im['id'], conversations_api)
          print_conversation_header("@#{user_name}", im['mention_count'] || 0)
          show_channel_messages(workspace, im['id'], @options[:limit], conversations_api, formatter)
        end
      end

      def display_unread_group_dms(workspace, group_dms, conversations_api, formatter)
        group_dms.each do |group_dm|
          print_conversation_header(group_dm_label.label(workspace, group_dm['id']), group_dm['mention_count'] || 0)
          show_channel_messages(workspace, group_dm['id'], @options[:limit], conversations_api, formatter)
        end
      end

      def print_conversation_header(label, mention_count)
        puts
        puts output.bold(label) + (mention_count.positive? ? " (#{mention_count} mentions)" : '')
        puts
      end

      # "No unread messages" only when nothing at all is unread, not merely
      # when the DMs and group DMs above are the only unreads.
      def display_unread_channels(workspace, data, conversations_api, formatter)
        unreads = data[:unread_channels]
        return puts('No unread messages') if [unreads, data[:unread_ims], data[:unread_group_dms]].all?(&:empty?)

        unreads.each { |ch| display_channel(workspace, ch, conversations_api, formatter) }
      end

      def display_channel(workspace, channel, conversations_api, formatter)
        name = unread_channel_name(workspace, channel['id']) || channel['id']
        puts
        puts "#{output.bold("##{name}")} (showing last #{@options[:limit]})"
        puts
        show_channel_messages(workspace, channel['id'], @options[:limit], conversations_api, formatter)
      end

      def show_threads(workspace, formatter)
        threads_response = runner.threads_api(workspace.name).get_view(limit: 20)
        return unless threads_response['ok']

        total_unreads = threads_response['total_unread_replies'] || 0
        return if total_unreads.zero?

        print_threads_header(total_unreads)
        (threads_response['threads'] || []).each { |t| display_thread(workspace, t, formatter) }
      end

      def print_threads_header(total_unreads)
        puts
        puts "#{output.bold('🧵 Threads')} (#{total_unreads} unread replies)"
        puts
      end

      def display_thread(workspace, thread, formatter)
        unread_replies = thread['unread_replies'] || []
        return if unread_replies.empty?

        print_thread_header(workspace, thread)
        print_thread_replies(workspace, thread, unread_replies, formatter)
        puts
      end

      def print_thread_header(workspace, thread)
        root_msg = thread['root_msg'] || {}
        channel_id = root_msg['channel']
        conversation_label = resolve_conversation_label(workspace, channel_id)
        root_user = extract_user_from_message(root_msg, workspace)

        puts "#{output.blue("  #{conversation_label}")} - thread by #{output.bold(root_user)}"
      end

      def print_thread_replies(workspace, thread, unread_replies, formatter)
        channel_id = (thread['root_msg'] || {})['channel']
        unread_replies.first(@options[:limit]).each do |reply|
          message = Models::Message.from_api(reply, channel_id: channel_id)
          puts "    #{formatter.format_simple(message, workspace: workspace, options: format_options)}"
        end
      end

      def show_channel_messages(workspace, channel_id, limit, api, formatter)
        messages = fetch_channel_messages(workspace, channel_id, limit, api)
        messages.each do |message|
          puts formatter.format_simple(message, workspace: workspace, options: format_options)
        end
      rescue ApiError => e
        puts output.dim("  (Could not fetch messages: #{e.message})")
      end

      def fetch_channel_messages(workspace, channel_id, limit, api)
        history = api.history(channel: channel_id, limit: limit)
        raw_messages = (history['messages'] || []).reverse
        messages = raw_messages.map { |msg| Models::Message.from_api(msg, channel_id: channel_id) }

        return messages unless @options[:reaction_timestamps]

        enricher = Services::ReactionEnricher.new(activity_api: runner.activity_api(workspace.name))
        enricher.enrich_messages(messages, channel_id)
      end

      def clear_unread(channel_name)
        target_workspaces.each do |ws|
          channel_name ? clear_single_channel(ws, channel_name) : clear_all_channels(ws)
        end
        0
      end

      def clear_single_channel(workspace, channel_name)
        channel_id = resolve_channel_id(workspace, channel_name)
        return unless unread_marker(workspace).mark_single_channel(channel_id)

        success("Marked ##{channel_name.delete_prefix('#')} as read on #{workspace.name}")
      end

      def clear_all_channels(workspace)
        counts = unread_marker(workspace).mark_all(options: { muted: @options[:muted] })
        success("Cleared #{counts[:dms]} DMs, #{counts[:group_dms]} group DMs, #{counts[:channels]} channels " \
                "and #{counts[:threads]} threads on #{workspace.name}")
      end

      def unread_marker(workspace)
        Services::UnreadMarker.new(
          conversations_api: runner.conversations_api(workspace.name),
          threads_api: runner.threads_api(workspace.name),
          client_api: runner.client_api(workspace.name),
          users_api: runner.users_api(workspace.name),
          on_debug: ->(msg) { debug(msg) }
        )
      end

      def resolve_channel_id(workspace, channel_name)
        return channel_name if channel_name.match?(/^[CDG][A-Z0-9]+$/)

        name = channel_name.delete_prefix('#')
        Services::ChannelLookup.new(runner: runner, cache_store: cache_store).find_id(workspace, name) ||
          raise(ConfigError, "Channel not found: ##{name}")
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
