# frozen_string_literal: true

module Slk
  module Commands
    # Uploads a file to a Slack channel, DM, or thread, with an optional comment
    # rubocop:disable Metrics/ClassLength
    class Upload < Base
      include WriteConfirmation

      Request = Data.define(:resolved, :raw_target, :path, :filename, :size, :title, :comment, :thread_ts)
      REFUSAL = 'Uploading a file to Slack needs a terminal prompt or --yes (use --dry-run to preview).'
      TS_PATTERN = Support::SlackIds::TS
      MAX_BYTES = 1024**3 # Slack's per-file limit

      def initialize(args, runner:, input: $stdin)
        @input = input
        super(args, runner: runner)
      end

      def execute
        result = validate_options
        return result if result

        reject_all_workspaces!('upload')
        ensure_can_confirm!(REFUSAL, input: @input) unless @options[:dry_run]
        req = build_request
        return run_dry_run(req) if @options[:dry_run]

        deliver_upload(req)
      end

      protected

      def default_options
        super.merge(thread: nil, title: nil, dry_run: false, yes: false)
      end

      def handle_option(arg, args, _remaining)
        case arg
        when '--thread', '-t' then @options[:thread] = option_value(arg, args)
        when '--title' then @options[:title] = option_value(arg, args)
        when '--dry-run' then @options[:dry_run] = true
        when '-y', '--yes' then @options[:yes] = true
        else return super
        end
        true
      end

      def help_text
        help = Support::HelpFormatter.new('slk upload <target> <file> [<comment>] [options]')
        help.description('Upload a file to a Slack channel, DM, or thread (asks to confirm unless --yes).')
        add_target_section(help)
        add_options_section(help)
        add_examples_section(help)
        help.render
      end

      private

      def build_request
        target, path = positional_args.first(2)
        raise UsageError, 'Usage: slk upload <target> <file> [<comment>] [options]' unless target && path

        size = checked_size(path)
        resolved = resolve_write_target(target)
        filename = File.basename(path)
        Request.new(resolved: resolved, raw_target: target, path: path, filename: filename, size: size,
                    title: @options[:title] || filename, comment: comment_text,
                    thread_ts: resolve_thread_ts(resolved))
      end

      def comment_text
        words = positional_args[2..] || []
        text = words.join(' ').strip
        text.empty? ? nil : text
      end

      def checked_size(path)
        raise UsageError, "No such file: #{path}" unless File.exist?(path)
        raise UsageError, "Not a regular file: #{path}" unless File.file?(path)
        raise UsageError, "Can't read #{path}" unless File.readable?(path)

        size = File.size(path)
        raise UsageError, "#{path} is empty; Slack won't take an empty file." if size.zero?
        raise UsageError, "#{path} is #{human_size(size)}; Slack's limit is 1 GB." if size > MAX_BYTES

        size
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

      def run_dry_run(req)
        if @options[:json]
          output_json(preview_payload(req, dry_run: true))
        else
          print_preview(req)
          puts '(dry run — nothing uploaded)'
        end
        0
      end

      def deliver_upload(req)
        print_preview(req) unless @options[:yes] || @options[:json]
        return cancel_upload unless confirm_write?('Upload this file?', refusal: REFUSAL, input: @input)

        report_uploaded(req, upload(req))
        0
      end

      def upload(req)
        runner.files_api(req.resolved.workspace.name).upload(
          bytes: File.binread(req.path), filename: req.filename, title: req.title,
          channel_id: req.resolved.channel_id, thread_ts: req.thread_ts, initial_comment: req.comment
        )
      end

      def cancel_upload
        info('Cancelled.')
        1
      end

      def print_preview(req)
        puts "Workspace: #{req.resolved.workspace.name}"
        puts "Target:    #{formatted_target(req)}"
        puts "File:      #{req.filename} (#{human_size(req.size)})"
        puts "Title:     #{req.title}" unless req.title == req.filename
        print_comment(req.comment)
      end

      def print_comment(comment)
        return unless comment

        puts 'Comment:'
        comment.each_line { |line| puts "  #{line.chomp}" }
      end

      def report_uploaded(req, response)
        file_id = response.dig('files', 0, 'id')
        return output_json(preview_payload(req, dry_run: false).merge(ok: true, file_id: file_id)) if @options[:json]

        id_label = (" [#{file_id}]" if file_id)
        success("Uploaded #{req.filename} to #{req.resolved.workspace.name}/#{formatted_target(req)}#{id_label}")
      end

      def formatted_target(req)
        dest = channel_display(req.resolved.workspace, req.resolved.channel_id, req.raw_target)
        req.thread_ts ? "#{dest} (thread #{req.thread_ts})" : dest
      end

      def preview_payload(req, dry_run:)
        workspace = req.resolved.workspace
        channel_id = req.resolved.channel_id
        { dry_run: dry_run, workspace: workspace.name, channel_id: channel_id,
          target: channel_display(workspace, channel_id, req.raw_target), thread_ts: req.thread_ts,
          file: req.filename, bytes: req.size, title: req.title, comment: req.comment }
      end

      def human_size(bytes)
        return "#{bytes} B" if bytes < 1024
        return format('%.1f KB', bytes / 1024.0) if bytes < 1024**2
        return format('%.1f MB', bytes / (1024.0**2)) if bytes < 1024**3

        format('%.1f GB', bytes / (1024.0**3))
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
          s.option('-t, --thread TS', 'Upload into a thread')
          s.option('--title TEXT', 'Title shown for the file (default: the file name)')
          s.option('--dry-run', 'Resolve target and preview without uploading')
          s.option('-y, --yes', 'Upload without interactive confirmation (required off-TTY)')
          s.option('-w, --workspace NAME', 'Workspace to upload in')
          s.option('--json', 'Output result or dry-run preview as JSON')
        end
      end

      def add_examples_section(help)
        help.section('EXAMPLES') do |s|
          s.example('slk upload #dev report.pdf --dry-run', 'Preview without uploading')
          s.example('slk upload @alice notes.pdf "Here are the notes" -y', 'DM a file with a comment')
          s.example('slk upload https://ws.slack.com/archives/C123/p1764878120441900 log.txt', 'Upload into a thread')
        end
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
