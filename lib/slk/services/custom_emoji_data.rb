# frozen_string_literal: true

module Slk
  module Services
    # Bound the encoded payload rather than just the size of files on disk.
    class CustomEmojiData
      MAX_ENTRY = 48 * 1024
      MAX_DOWNLOADS = 60
      BUILD_TIMEOUT = 10
      NAME = /\A#{EmojiInliner::NAME}\z/

      # Use the same guarded downloads and atomic writes as workspace icons.
      class ImageCache < AvatarCache
        attr_reader :images_dir

        def initialize(dir)
          super(api_client: nil)
          @images_dir = dir
        end

        def store(name, url, deadline:)
          return unless NAME.match?(name)

          image = download(url, deadline: deadline)
          write(name, *image) if image && image.first.bytesize <= MAX_ENTRY
        end

        private

        def prepare_images_dir
          return safe_images_dir?(images_dir) if File.directory?(images_dir)

          super
        end

        def avatar_path(name, ext)
          File.join(images_dir, "#{name}.#{ext}")
        end
      end

      def initialize(dir, workspace, api)
        @dir = File.join(dir, workspace)
        @api = api
        @downloader = ImageCache.new(@dir)
      end

      def build(names)
        @attempts = 0
        result = {}
        @deadline = monotonic_time + BUILD_TIMEOUT
        collect_images(names, result)
        result
      end

      private

      def monotonic_time
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def collect_images(names, result)
        remaining = 160 * 1024
        names.each do |name|
          break if result.size >= 40 || monotonic_time >= @deadline

          uri = image(name)
          next unless uri && uri.bytesize <= MAX_ENTRY
          break if uri.bytesize > remaining

          remaining -= uri.bytesize
          result[name] = uri
        end
      end

      def image(name)
        @downloader.data_uri(resolve(name), max_bytes: MAX_ENTRY)
      rescue StandardError
        nil
      end

      def cached(name)
        AvatarCache::MIME_BY_EXTENSION.each_key do |ext|
          path = File.join(@dir, "#{name}.#{ext}")
          return path if File.file?(path) && !File.symlink?(path)
        end
        nil
      end

      def resolve(name)
        seen = Set.new
        while NAME.match?(name) && seen.add?(name)
          path = cached(name)
          return path if path

          url = catalog[name]
          return unless url
          return download(name, url) unless url.start_with?('alias:')

          name = url.delete_prefix('alias:')
        end
      end

      def catalog
        @catalog ||= @api.custom_emoji
      rescue StandardError
        @catalog = {}
      end

      def download(name, url)
        return unless url.start_with?('https://') && @attempts < MAX_DOWNLOADS

        ext = File.extname(URI.parse(url).path).delete_prefix('.').downcase
        return unless ext.empty? || AvatarCache::MIME_BY_EXTENSION.key?(ext)

        return if monotonic_time >= @deadline

        @attempts += 1
        @downloader.store(name, url, deadline: @deadline)
      end
    end
  end
end
