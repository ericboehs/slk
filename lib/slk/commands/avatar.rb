# frozen_string_literal: true

require_relative '../support/help_formatter'

module Slk
  module Commands
    # Fetch a user's Slack avatar into the local image cache and print where it
    # landed. Examples:
    #   slk avatar                # self
    #   slk avatar @alex
    #   slk avatar U04NLHAKX6V --data-uri
    #   slk avatar @alex @grace --json
    # rubocop:disable Metrics/ClassLength
    class Avatar < Base
      def execute
        result = validate_options
        return result if result

        entries = resolve_user_ids.map { |user_id| entry_for(user_id) }
        @options[:json] ? render_json(entries) : render_paths(entries)
      rescue ApiError => e
        error(e.message)
        1
      end

      protected

      def default_options
        super.merge(refresh: false, data_uri: false)
      end

      def handle_option(arg, _args, _remaining)
        case arg
        when '--refresh', '--no-cache' then @options[:refresh] = true
        when '--data-uri' then @options[:data_uri] = true
        else return super
        end
        true
      end

      def help_text
        help = Support::HelpFormatter.new('slk avatar [user...] [options]')
        help.description('Cache a Slack user avatar and print the local file path.')
        help.note('TARGET is a user ID (U..., W..., B...), @handle, or name, resolved')
        help.note('the same way as `slk who`. No target means you.')
        help.note("The image is kept in #{Support::XdgPaths.new.cache_dir}/images/.")
        add_options_section(help)
        add_examples_section(help)
        help.render
      end

      private

      def add_options_section(help)
        help.section('OPTIONS') do |section|
          section.option('-w, --workspace NAME', 'Workspace the user is in')
          section.option('--refresh', 'Download again even when a copy is cached')
          section.option('--data-uri', 'Print a data: URI instead of a path')
          section.option('--json', 'User id, path, mime type, and size')
        end
      end

      def add_examples_section(help)
        help.section('EXAMPLES') do |section|
          section.example('slk avatar', 'Your own avatar')
          section.example('slk avatar @alex', 'Cache and print someone else\'s')
          section.example('slk avatar U04NLHAKX6V --data-uri', 'Inline image data for a widget')
          section.example('slk avatar @alex @grace --json', 'Both, as JSON')
        end
      end

      def resolve_user_ids
        targets = positional_args.empty? ? [nil] : positional_args
        targets.flat_map { |target| target_resolver.resolve(target) }.uniq
      end

      def target_resolver
        Services::WhoTargetResolver.new(
          workspace: workspace, cache_store: cache_store, api_client: api_client,
          output: output, options: @options
        )
      end

      def workspace
        @workspace ||= runner.workspace(@options[:workspace])
      end

      def entry_for(user_id)
        cached = avatar_cache.cached_path(user_id)
        path = avatar_cache.fetch(workspace, user_id, refresh: @options[:refresh])
        return { user_id: user_id } unless path

        entry_payload(user_id, path, cached)
      rescue ApiError => e
        debug("No avatar for #{user_id}: #{e.message}")
        { user_id: user_id }
      end

      def entry_payload(user_id, path, cached)
        {
          user_id: user_id, path: path, cached: !cached.nil?,
          mime: avatar_cache.mime_type(path), bytes: File.size(path),
          data_uri: @options[:data_uri] ? avatar_cache.data_uri(path) : nil
        }
      end

      def render_json(entries)
        return failure(entries) if entries.any? { |entry| entry[:path].nil? }

        payload = entries.map { |entry| json_entry(entry) }
        output_json(payload.size == 1 ? payload.first : payload)
        0
      end

      def json_entry(entry)
        payload = entry.except(:data_uri)
        payload[:data_uri] = entry[:data_uri] if @options[:data_uri]
        payload
      end

      def render_paths(entries)
        found, missing = entries.partition { |entry| entry[:path] }
        found.each { |entry| puts path_line(entry, single: entries.size == 1) }
        missing.each { |entry| error("No avatar found for #{entry[:user_id]}") }
        missing.empty? ? 0 : 1
      end

      def path_line(entry, single:)
        value = @options[:data_uri] ? entry[:data_uri] : entry[:path]
        single ? value.to_s : "#{entry[:user_id]}\t#{value}"
      end

      def failure(entries)
        entries.reject { |entry| entry[:path] }.each do |entry|
          error("No avatar found for #{entry[:user_id]}")
        end
        1
      end

      def avatar_cache
        @avatar_cache ||= Services::AvatarCache.new(
          api_client: api_client, on_debug: ->(message) { debug(message) }
        )
      end
      # rubocop:enable Metrics/ClassLength
    end
  end
end
