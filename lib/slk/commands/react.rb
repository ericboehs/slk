# frozen_string_literal: true

module Slk
  module Commands
    # Adds or removes an emoji reaction on a Slack message
    # rubocop:disable Metrics/ClassLength
    class React < Base
      include WriteConfirmation

      Request = Data.define(:resolved, :raw_target, :timestamp, :emoji)
      REFUSAL = 'Changing a Slack reaction needs a terminal prompt or --yes (use --dry-run to preview).'
      TS_PATTERN = Support::SlackIds::TS
      EMOJI_NAME_PATTERN = /\A[a-zA-Z0-9_+-]+(?:::[a-zA-Z0-9_-]+)?\z/

      # Slack knows an emoji under one name, and reactions.add rejects the
      # others with invalid_name. The built-in map carries gemoji aliases and
      # custom-looking names for the same character (`thumbsup` for `+1`,
      # `thinking` for `thinking_face`, `party-blob` for `tada`), so reversing
      # it first-wins picks names Slack does not accept. These win over it.
      CANONICAL_REACTION_NAMES = {
        '👍' => '+1', '👎' => '-1', '🎉' => 'tada', '🤔' => 'thinking_face', '🚶' => 'walking'
      }.freeze

      UNICODE_TO_NAME = begin
        map = {}
        Formatters::EmojiReplacer::EMOJI_MAP.each do |name, unicode|
          clean = unicode.delete("\uFE0F")
          map[clean] ||= name
        end
        map.merge(CANONICAL_REACTION_NAMES).freeze
      end

      def initialize(args, runner:, input: $stdin)
        @input = input
        super(args, runner: runner)
      end

      def execute
        result = validate_options
        return result if result

        reject_all_workspaces!('react')
        req = build_request
        return run_dry_run(req) if @options[:dry_run]

        apply_reaction(req)
      end

      protected

      def default_options
        super.merge(remove: false, dry_run: false, yes: false)
      end

      def handle_option(arg, _args, _remaining)
        case arg
        when '--remove', '-r' then @options[:remove] = true
        when '--dry-run' then @options[:dry_run] = true
        when '-y', '--yes' then @options[:yes] = true
        else return super
        end
        true
      end

      def help_text
        help = Support::HelpFormatter.new('slk react <url> <emoji> | slk react <target> <ts> <emoji> [options]')
        help.description('Add or remove an emoji reaction on a Slack message (asks to confirm unless --yes).')
        add_options_section(help)
        add_examples_section(help)
        help.render
      end

      private

      def build_request
        first = positional_args.first
        raise UsageError, usage_message unless first

        parsed = Support::SlackUrlParser.new.parse(first)
        return build_url_request(first, parsed) if parsed

        build_channel_request
      end

      def build_url_request(url, parsed)
        unless parsed.message?
          raise UsageError, 'URL must point to a specific message (e.g. .../archives/C123/p1234567890123456).'
        end
        raise UsageError, usage_message unless positional_args.length == 2

        Request.new(
          resolved: target_resolver.resolve(url, default_workspace: nil),
          raw_target: url,
          timestamp: parsed.msg_ts,
          emoji: normalize_emoji(positional_args[1])
        )
      end

      def build_channel_request
        raise UsageError, usage_message unless positional_args.length == 3

        target, timestamp, raw_emoji = positional_args
        validate_ts!(timestamp)
        default_ws = workspace_for_resolution!
        Request.new(
          resolved: target_resolver.resolve(target, default_workspace: default_ws),
          raw_target: target, timestamp: timestamp, emoji: normalize_emoji(raw_emoji)
        )
      end

      def workspace_for_resolution!
        workspace_for_resolution || raise(ConfigError, 'No workspace specified and no primary workspace configured')
      end

      def validate_ts!(timestamp)
        return if timestamp.match?(TS_PATTERN)

        raise UsageError, "Invalid message timestamp '#{timestamp}'. Expected Slack ts like 1764878120.441900."
      end

      def normalize_emoji(raw)
        trimmed = raw.to_s.strip
        raise UsageError, 'Emoji name cannot be empty.' if trimmed.empty?

        mapped = UNICODE_TO_NAME[trimmed.delete("\uFE0F")]
        return mapped if mapped

        name = trimmed.delete_prefix(':').delete_suffix(':')
        raise UsageError, "Invalid emoji name '#{raw}'." unless name.match?(EMOJI_NAME_PATTERN)

        name
      end

      def action_verb
        @options[:remove] ? 'Remove' : 'Add'
      end

      def run_dry_run(req)
        if @options[:json]
          output_json(reaction_payload(req, dry_run: true))
        else
          print_preview(req)
          puts '(dry run — nothing changed)'
        end
        0
      end

      def apply_reaction(req)
        ensure_can_confirm!(REFUSAL, input: @input)
        print_preview(req) unless @options[:yes]
        prompt = "#{action_verb} :#{req.emoji}: reaction?"
        return cancel_reaction unless confirm_write?(prompt, refusal: REFUSAL, input: @input)

        call_reactions_api(req)
        report_done(req)
        0
      end

      def call_reactions_api(req)
        api = runner.reactions_api(req.resolved.workspace.name)
        if @options[:remove]
          api.remove(channel: req.resolved.channel_id, timestamp: req.timestamp, name: req.emoji)
        else
          api.add(channel: req.resolved.channel_id, timestamp: req.timestamp, name: req.emoji)
        end
      end

      def cancel_reaction
        info('Cancelled.')
        1
      end

      def print_preview(req)
        dest = channel_display(req.resolved.workspace, req.resolved.channel_id, req.raw_target)
        preview_puts "Workspace: #{req.resolved.workspace.name}"
        preview_puts "Target:    #{dest} [ts #{req.timestamp}]"
        preview_puts "Action:    #{action_verb.downcase} :#{req.emoji}:"
      end

      def report_done(req)
        return output_json(reaction_payload(req, dry_run: false).merge(ok: true)) if @options[:json]

        past = @options[:remove] ? 'Removed' : 'Added'
        success("#{past} :#{req.emoji}: on #{req.resolved.workspace.name}/#{formatted_target(req)}")
      end

      def formatted_target(req)
        dest = channel_display(req.resolved.workspace, req.resolved.channel_id, req.raw_target)
        "#{dest} [ts #{req.timestamp}]"
      end

      def reaction_payload(req, dry_run:)
        {
          dry_run: dry_run,
          action: @options[:remove] ? 'remove' : 'add',
          workspace: req.resolved.workspace.name,
          channel_id: req.resolved.channel_id,
          target: channel_display(req.resolved.workspace, req.resolved.channel_id, req.raw_target),
          timestamp: req.timestamp,
          emoji: req.emoji
        }
      end

      def usage_message
        'Usage: slk react <url> <emoji> [--remove] | slk react <target> <ts> <emoji> [--remove]'
      end

      def add_options_section(help)
        help.section('OPTIONS') do |s|
          s.option('-r, --remove', 'Remove reaction instead of adding it')
          s.option('--dry-run', 'Resolve target and preview without changing reactions')
          s.option('-y, --yes', 'Act without interactive confirmation (required off-TTY)')
          s.option('-w, --workspace NAME', 'Workspace to act in (for non-URL targets)')
          s.option('--json', 'Output result or dry-run preview as JSON')
        end
      end

      def add_examples_section(help)
        help.section('EXAMPLES') do |s|
          s.example('slk react https://ws.slack.com/archives/C123/p1764878120441900 :eyes:', 'Add 👀 reaction')
          s.example('slk react #dev 1764878120.441900 👍 --dry-run', 'Preview adding thumbsup')
          s.example('slk react https://ws.slack.com/archives/C123/p1764878120441900 eyes -r -y', 'Remove reaction')
        end
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
