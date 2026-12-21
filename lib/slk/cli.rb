# frozen_string_literal: true

module Slk
  # Command-line interface entry point that dispatches to commands
  # rubocop:disable Metrics/ClassLength
  class CLI
    COMMANDS = {
      'status' => Commands::Status,
      'presence' => Commands::Presence,
      'dnd' => Commands::Dnd,
      'messages' => Commands::Messages,
      'thread' => Commands::Thread,
      'send' => Commands::Send,
      'react' => Commands::React,
      'upload' => Commands::Upload,
      'unread' => Commands::Unread,
      'catchup' => Commands::Catchup,
      'activity' => Commands::Activity,
      'later' => Commands::Later,
      'search' => Commands::Search,
      'sent' => Commands::Sent,
      'preset' => Commands::Preset,
      'workspaces' => Commands::Workspaces,
      'cache' => Commands::Cache,
      'emoji' => Commands::Emoji,
      'config' => Commands::Config,
      'help' => Commands::Help,
      'debug' => Commands::Debug,
      'who' => Commands::Who,
      'avatar' => Commands::Avatar,
      'huddles' => Commands::Huddles,
      'org' => Commands::Org,
      'deactivations' => Commands::Deactivations
    }.freeze

    def initialize(argv, output: nil)
      @argv = argv.dup
      @output = output || Formatters::Output.new
      @output_injected = !output.nil?
    end

    def run
      command_name, *args = @argv

      return show_help if help_requested?(command_name)
      return show_version if version_requested?(command_name)

      dispatch_command(command_name, args)
    rescue Interrupt
      handle_interrupt
    rescue StandardError => e
      handle_error(e)
    end

    private

    def help_requested?(command_name)
      command_name.nil? || command_name == '--help' || command_name == '-h'
    end

    def version_requested?(command_name)
      ['--version', '-V', 'version'].include?(command_name)
    end

    def show_help
      run_command('help', [])
    end

    def show_version
      @output.puts "slk v#{VERSION}"
      0
    end

    def dispatch_command(command_name, args)
      if COMMANDS[command_name]
        run_command(command_name, args)
      elsif preset_exists?(command_name)
        run_command('preset', [command_name] + args)
      else
        show_unknown_command(command_name)
      end
    rescue ConfigError, EncryptionError, ApiError, UsageError => e
      handle_known_error(e)
    end

    def show_unknown_command(command_name)
      @output.error("Unknown command: #{command_name}")
      @output.puts
      @output.puts "Run 'slk help' for available commands."
      1
    end

    def handle_known_error(error)
      label = error_label(error)
      @output.error(label ? "#{label}: #{error.message}" : error.message)
      # error.log exists to investigate faults after the fact. A mistyped flag
      # or an unparseable time is not one, and filing a backtrace for it both
      # buries the real entries and contradicts what UsageError promises.
      log_error(error) unless error.is_a?(UsageError)
      1
    end

    def error_label(error)
      case error
      when EncryptionError then 'Encryption error'
      when ApiError then 'API error'
      end
    end

    def handle_interrupt
      @output.puts
      @output.puts 'Interrupted.'
      130
    end

    def handle_error(error)
      @output.error("Unexpected error: #{error.message}")
      log_path = log_error(error)
      @output.puts "Details logged to: #{log_path}" if log_path
      1
    end

    def run_command(name, args)
      command_class = COMMANDS[name]
      return 1 unless command_class

      runner = build_runner(args)
      execute_command(command_class, args, runner)
    ensure
      runner&.api_client&.close
    end

    def build_runner(args)
      verbose = verbose_mode?(args)
      very_verbose = args.include?('-vv') || args.include?('--very-verbose')
      markdown = args.include?('--markdown')
      output = @output_injected ? @output : build_output(verbose: verbose, markdown: markdown)
      runner = Runner.new(output: output)
      setup_verbose_logging(runner, output) if verbose
      setup_very_verbose_logging(runner, output) if very_verbose
      runner
    end

    def build_output(verbose:, markdown:)
      if markdown
        Formatters::MarkdownOutput.new(verbose: verbose)
      else
        Formatters::Output.new(verbose: verbose)
      end
    end

    def setup_verbose_logging(runner, output)
      runner.api_client.on_request = lambda { |method, count|
        output.debug("[API ##{count}] #{method}")
      }
      runner.api_client.on_response = lambda { |method, code, headers|
        next unless code == 'rate-wait'

        output.warn("Rate limited on #{method}; sleeping #{headers['sleep_seconds']}s and retrying...")
      }
    end

    def setup_very_verbose_logging(runner, output)
      setup_response_header_logging(runner, output)
      setup_request_body_logging(runner, output)
      setup_response_body_logging(runner, output)
      setup_cache_logging(runner, output)
    end

    def setup_response_header_logging(runner, output)
      runner.api_client.on_response = lambda { |method, code, headers|
        next if headers.empty?

        elapsed = headers.delete('elapsed_ms')
        req_id = headers.delete('X-Slack-Req-Id')
        rate_parts = headers.map { |k, v| "#{k.sub('X-RateLimit-', '')}=#{v}" }

        parts = ["#{elapsed}ms"]
        parts << "req=#{req_id}" if req_id
        parts.concat(rate_parts)
        output.debug("  #{method} #{code}: #{parts.join(', ')}")
      }
    end

    def setup_request_body_logging(runner, output)
      runner.api_client.on_request_body = lambda { |method, body|
        truncated = body.length > 500 ? "#{body[0..500]}..." : body
        output.debug("  #{method} request: #{truncated}")
      }
    end

    def setup_response_body_logging(runner, output)
      runner.api_client.on_response_body = lambda { |method, body|
        truncated = body.length > 500 ? "#{body[0..500]}..." : body
        output.debug("  #{method} response: #{truncated}")
      }
    end

    def setup_cache_logging(runner, output)
      runner.cache_store.on_cache_access = lambda { |type, _workspace, key, hit, value|
        status = hit ? "HIT (#{value})" : 'MISS'
        output.debug("  [Cache] #{type} #{key}: #{status}")
      }
    end

    def execute_command(command_class, args, runner)
      command = command_class.new(args, runner: runner)
      result = command.execute
      log_api_call_count(runner) if verbose_mode?(args)
      result
    end

    def verbose_mode?(args)
      args.include?('-v') || args.include?('--verbose') ||
        args.include?('-vv') || args.include?('--very-verbose')
    end

    def log_api_call_count(runner)
      return unless runner.api_client.call_count.positive?

      runner.output.debug("Total API calls: #{runner.api_client.call_count}")
    end

    def preset_exists?(name)
      Services::PresetStore.new.exists?(name)
    end

    def log_error(error)
      Support::ErrorLogger.log(error)
    end
  end
  # rubocop:enable Metrics/ClassLength
end
