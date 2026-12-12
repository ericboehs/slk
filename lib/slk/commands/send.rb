# frozen_string_literal: true

module Slk
  module Commands
    # Sends a message to a Slack channel, DM, or thread
    # rubocop:disable Metrics/ClassLength
    class Send < Base
      include WriteConfirmation

      Request = Data.define(:resolved, :raw_target, :text, :thread_ts, :broadcast)
      REFUSAL = 'Sending a Slack message needs a terminal prompt or --yes (use --dry-run to preview).'
      TS_PATTERN = Support::SlackIds::TS

      def initialize(args, runner:, input: $stdin)
        @input = input
        super(args, runner: runner)
      end

      def execute
        result = validate_options
        return result if result

        reject_all_workspaces!('send')
        ensure_can_confirm!(REFUSAL, input: @input) unless @options[:dry_run]
        reject_stdin_without_yes!
        req = build_request
        return run_dry_run(req) if @options[:dry_run]

        deliver_message(req)
      end

      protected

      def default_options
        super.merge(thread: nil, broadcast: false, dry_run: false, yes: false, stdin: false)
      end

      def handle_option(arg, args, _remaining)
        case arg
        when '--thread', '-t' then @options[:thread] = option_value(arg, args)
        when '--broadcast' then @options[:broadcast] = true
        when '--dry-run' then @options[:dry_run] = true
        when '-y', '--yes' then @options[:yes] = true
        when '--stdin' then @options[:stdin] = true
        else return super
        end
        true
      end

      def help_text
        help = Support::HelpFormatter.new('slk send <target> [<message>] [options]')
        help.description('Send a message to a Slack channel, DM, or thread (asks to confirm unless --yes).')
        add_target_section(help)
        add_options_section(help)
        add_examples_section(help)
        help.render
      end

      private

      def build_request
        target, text = extract_target_and_text
        resolved = resolve_send_target(target)
        thread_ts = resolve_thread_ts(resolved)
        Request.new(
          resolved: resolved,
          raw_target: target,
          text: text,
          thread_ts: thread_ts,
          broadcast: broadcast_reply?(thread_ts)
        )
      end

      def extract_target_and_text
        target = positional_args.first
        raise UsageError, 'Usage: slk send <target> <message> [options]' unless target

        text = read_message_text
        raise UsageError, 'Message text cannot be empty.' if text.strip.empty?

        [target, text]
      end

      def read_message_text
        if @options[:stdin]
          if positional_args.length > 1
            raise UsageError, 'Pass message either as an argument or with --stdin, not both.'
          end

          return @input.read.to_s.chomp
        end

        rest = positional_args[1..] || []
        raise UsageError, 'Usage: slk send <target> <message> (or pass --stdin)' if rest.empty?

        rest.join(' ')
      end

      # The body arrives on stdin, so the confirmation prompt would consume it
      # instead of an answer. --yes is the only way to send one non-interactively.
      def reject_stdin_without_yes!
        return unless @options[:stdin] && !@options[:yes] && !@options[:dry_run]

        raise UsageError, '--stdin needs --yes: the confirmation prompt cannot read from stdin.'
      end

      def resolve_send_target(target)
        parsed = Support::SlackUrlParser.new.parse(target)
        default_ws = parsed ? nil : workspace_for_resolution
        raise ConfigError, 'No workspace specified and no primary workspace configured' unless parsed || default_ws

        target_resolver.resolve(target, default_workspace: default_ws)
      end

      def resolve_thread_ts(resolved)
        explicit = @options[:thread]
        if explicit
          validate_ts!(explicit)
          return explicit
        end

        resolved.thread_ts || resolved.msg_ts
      end

      def validate_ts!(timestamp)
        return if timestamp.match?(TS_PATTERN)

        raise UsageError, "Invalid thread timestamp '#{timestamp}'. Expected Slack ts like 1764878120.441900."
      end

      def broadcast_reply?(thread_ts)
        return false unless @options[:broadcast]
        raise UsageError, '--broadcast can only be used when replying to a thread.' unless thread_ts

        true
      end

      def run_dry_run(req)
        if @options[:json]
          output_json(preview_payload(req, dry_run: true))
        else
          print_preview(req)
          puts '(dry run — nothing sent)'
        end
        0
      end

      def deliver_message(req)
        ensure_can_confirm!(REFUSAL, input: @input)
        print_preview(req) unless @options[:yes] || @options[:json]
        return cancel_send unless confirm_write?('Send this message?', refusal: REFUSAL, input: @input)

        report_sent(req, post_request(req))
        0
      end

      def post_request(req)
        runner.chat_api(req.resolved.workspace.name).post_message(
          channel: req.resolved.channel_id, text: req.text,
          thread_ts: req.thread_ts, reply_broadcast: req.broadcast
        )
      end

      def cancel_send
        info('Cancelled.')
        1
      end

      def print_preview(req)
        puts "Workspace: #{req.resolved.workspace.name}"
        puts "Target:    #{formatted_target(req)}"
        puts "Broadcast: #{req.broadcast ? 'yes' : 'no'}" if req.thread_ts
        puts 'Message:'
        req.text.each_line { |line| puts "  #{line.chomp}" }
      end

      def report_sent(req, response)
        return output_json(preview_payload(req, dry_run: false).merge(ok: true, ts: response['ts'])) if @options[:json]

        ts_label = (" [ts #{response['ts']}]" if response['ts'])
        success("Sent to #{req.resolved.workspace.name}/#{formatted_target(req)}#{ts_label}")
      end

      def formatted_target(req)
        dest = channel_display(req.resolved.workspace, req.resolved.channel_id, req.raw_target)
        req.thread_ts ? "#{dest} (thread #{req.thread_ts})" : dest
      end

      def preview_payload(req, dry_run:)
        {
          dry_run: dry_run,
          workspace: req.resolved.workspace.name,
          channel_id: req.resolved.channel_id,
          target: channel_display(req.resolved.workspace, req.resolved.channel_id, req.raw_target),
          thread_ts: req.thread_ts,
          reply_broadcast: req.broadcast,
          text: req.text
        }
      end

      def add_target_section(help)
        help.section('TARGETS') do |s|
          s.option('#channel', 'Channel name (with or without #)')
          s.option('@user', 'Direct message with user')
          s.option('C0123ABC', 'Channel, DM, or group DM ID')
          s.option('https://.../p...', 'Slack message or thread URL (auto-selects workspace & thread)')
        end
      end

      def add_options_section(help)
        help.section('OPTIONS') do |s|
          s.option('-t, --thread TS', 'Reply to thread timestamp')
          s.option('--broadcast', 'Also post thread reply to the channel')
          s.option('--stdin', 'Read message body from stdin (requires --yes)')
          s.option('--dry-run', 'Resolve target and preview without sending')
          s.option('-y, --yes', 'Send without interactive confirmation (required off-TTY)')
          s.option('-w, --workspace NAME', 'Workspace to send in')
          s.option('--json', 'Output result or dry-run preview as JSON')
        end
      end

      def add_examples_section(help)
        help.section('EXAMPLES') do |s|
          s.example('slk send #general "Deploying now" --dry-run', 'Preview without sending')
          s.example('slk send https://ws.slack.com/archives/C123/p1764878120441900 "On it!"', 'Reply in thread')
          s.example('printf "line 1\nline 2" | slk send @alice --stdin -y', 'Send multi-line DM')
        end
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
