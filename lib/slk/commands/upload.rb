# frozen_string_literal: true

module Slk
  module Commands
    # Uploads a file to a Slack channel, DM, or thread, with an optional comment
    # rubocop:disable Metrics/ClassLength
    class Upload < Base
      include WriteConfirmation

      Request = Data.define(:resolved, :raw_target, :io, :filename, :size, :title, :comment, :thread_ts)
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
        run_request(build_request)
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

        io = open_checked(path)
        close_on_error(io) { request_for(target, path, io) }
      end

      def request_for(target, path, io)
        resolved = resolve_write_target(target)
        filename = File.basename(path)
        Request.new(resolved: resolved, raw_target: target, io: io, filename: filename, size: File.size(io),
                    title: @options[:title] || filename, comment: comment_text,
                    thread_ts: resolve_thread_ts(resolved))
      end

      def run_request(req)
        @options[:dry_run] ? run_dry_run(req) : deliver_upload(req)
      ensure
        req.io.close
      end

      def close_on_error(io)
        yield
      rescue StandardError
        io.close
        raise
      end

      def comment_text
        words = positional_args[2..] || []
        text = words.join(' ').strip
        text.empty? ? nil : text
      end

      # Opens the file once and checks the open handle (fstat), so the file that
      # is previewed, confirmed and sent is the same one even if the path is
      # swapped in between.
      def open_checked(path)
        raise UsageError, "No such file: #{path}" unless File.exist?(path)
        raise UsageError, "Not a regular file: #{path}" unless File.file?(path)
        raise UsageError, "Can't read #{path}" unless File.readable?(path)

        io = open_readonly(path)
        close_on_error(io) { check_open_file(io, path) }
        io
      end

      def open_readonly(path)
        File.open(path, open_flags)
      rescue Errno::EACCES
        raise UsageError, "Can't read #{path}"
      rescue Errno::ENOENT
        raise UsageError, "No such file: #{path}"
      rescue Errno::EISDIR
        raise UsageError, "Not a regular file: #{path}"
      end

      # Non-blocking, so a path swapped for a FIFO can't hang. Not on Windows,
      # where Ruby's NONBLOCK has the value of write-only: every read then fails.
      def open_flags
        flags = File::RDONLY | File::BINARY
        Gem.win_platform? ? flags : flags | File::NONBLOCK
      end

      def check_open_file(io, path)
        raise UsageError, "Not a regular file: #{path}" unless io.stat.file?

        size = File.size(io)
        raise UsageError, "#{path} is empty; Slack won't take an empty file." if size.zero?
        raise UsageError, "#{path} is #{human_size(size)}; Slack's limit is 1 GB." if size > MAX_BYTES
      end

      # Reads exactly the confirmed number of bytes from the handle opened and
      # checked before the prompt; a file that grew or shrank since is refused.
      def confirmed_bytes(req)
        req.io.rewind
        bytes = req.io.read(req.size) || ''
        return bytes if bytes.bytesize == req.size && req.io.read(1).nil?

        raise UsageError, "#{req.filename} changed after it was confirmed; nothing uploaded."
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
        print_preview(req) unless @options[:yes]
        return cancel_upload unless confirm_write?('Upload this file?', refusal: REFUSAL, input: @input)

        report_uploaded(req, upload(req))
        0
      end

      def upload(req)
        runner.files_api(req.resolved.workspace.name).upload(
          bytes: confirmed_bytes(req), filename: req.filename, title: req.title,
          channel_id: req.resolved.channel_id, thread_ts: req.thread_ts, initial_comment: req.comment
        )
      end

      def cancel_upload
        info('Cancelled.')
        1
      end

      # File names, titles and comments are shown with control characters
      # escaped, so a name holding a newline or ANSI codes can't fake a line
      # of the preview (a second "Target:") above the prompt.
      def print_preview(req)
        preview_puts "Workspace: #{req.resolved.workspace.name}"
        preview_puts "Target:    #{safe_text(formatted_target(req))}"
        print_file(req)
        print_comment(req.comment)
      end

      def print_file(req)
        preview_puts "File:      #{safe_text(req.filename)} (#{human_size(req.size)})"
        preview_puts "Title:     #{safe_text(req.title)}" unless req.title == req.filename
      end

      def print_comment(comment)
        return unless comment

        preview_puts 'Comment:'
        comment.each_line { |line| preview_puts "  #{safe_text(line.chomp)}" }
      end

      def report_uploaded(req, response)
        file_id = response.dig('files', 0, 'id')
        return output_json(preview_payload(req, dry_run: false).merge(ok: true, file_id: file_id)) if @options[:json]

        id_label = (" [#{file_id}]" if file_id)
        target = "#{req.resolved.workspace.name}/#{safe_text(formatted_target(req))}"
        success("Uploaded #{safe_text(req.filename)} to #{target}#{id_label}")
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
