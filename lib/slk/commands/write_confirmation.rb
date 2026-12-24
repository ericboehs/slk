# frozen_string_literal: true

module Slk
  module Commands
    # Confirmation prompt shared by mutating commands (send, react, upload).
    # Without a terminal there is nobody to ask, so the caller must pass --yes.
    module WriteConfirmation
      private

      def ensure_can_confirm!(refusal, input: $stdin)
        return if @options[:yes]
        raise UsageError, refusal unless input.tty?
        return unless @options[:quiet]

        raise UsageError, '--quiet needs --yes: it hides the preview and the confirmation prompt.'
      end

      def confirm_write?(question, refusal:, input: $stdin)
        return true if @options[:yes]

        ensure_can_confirm!(refusal, input: input)
        @options[:json] ? output.err_print("#{question} [y/N] ") : output.print("#{question} [y/N] ")
        input.gets.to_s.strip.downcase.start_with?('y')
      end

      # Preview lines before a prompt. With --json, stdout carries only the JSON
      # result, so the preview goes to stderr instead of being skipped: the
      # prompt still needs something to confirm.
      def preview_puts(line = '')
        @options[:json] ? output.err_puts(line) : puts(line)
      end

      # Escapes control characters (newlines, ANSI escapes) and invisible ones
      # (text direction, zero width) in untrusted text shown in the terminal, so
      # it can't fake extra preview lines or show a file name's ending reversed.
      def safe_text(text)
        text.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
            .gsub(/[[:cntrl:]\p{Cf}]/) { |c| c.dump[1..-2] }
      end

      def reject_all_workspaces!(command_name)
        return unless @options[:all]

        raise UsageError, "--all cannot be used with `slk #{command_name}`; specify a single workspace."
      end

      def workspace_for_resolution
        return runner.workspace(@options[:workspace]) if @options[:workspace]

        begin
          runner.workspace
        rescue ConfigError
          nil
        end
      end

      def channel_display(workspace, channel_id, raw_target)
        cached = cache_store.get_channel_name(workspace.name, channel_id)
        return "##{cached} (#{channel_id})" if cached
        return "#{raw_target} (#{channel_id})" if friendly_raw_target?(raw_target, channel_id)

        channel_id
      end

      def friendly_raw_target?(raw_target, channel_id)
        raw_target && !raw_target.include?('slack.com') && raw_target != channel_id
      end

      # A Slack URL names its own workspace; anything else resolves in -w or the primary one
      def resolve_write_target(target)
        parsed = Support::SlackUrlParser.new.parse(target)
        default_ws = parsed ? nil : workspace_for_resolution
        raise ConfigError, 'No workspace specified and no primary workspace configured' unless parsed || default_ws

        target_resolver.resolve(target, default_workspace: default_ws)
      end

      def target_resolver
        @target_resolver ||= Services::TargetResolver.new(runner: runner, cache_store: cache_store)
      end
    end
  end
end
