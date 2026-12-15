# frozen_string_literal: true

require 'tempfile'

module Slk
  module Services
    # Bound the encoded payload rather than just the size of files on disk.
    class CustomEmojiData
      MAX_ENTRY = 48 * 1024
      NAME = /\A#{EmojiInliner::NAME}\z/
      SIPS = '/usr/bin/sips'
      SIGNATURES = {
        'image/png' => /\A\x89PNG\r\n\x1a\n/n,
        'image/jpeg' => /\A\xff\xd8\xff/n,
        'image/gif' => /\AGIF8[79]a/n,
        'image/webp' => /\ARIFF.{4}WEBP/mn
      }.freeze

      # Use the same guarded downloads and atomic writes as workspace icons.
      class ImageCache < AvatarCache
        attr_reader :images_dir

        def initialize(dir)
          super(api_client: nil)
          @images_dir = dir
        end

        def store(name, url)
          return unless NAME.match?(name)

          image = download(url)
          write(name, *image) if image
        end

        private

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
        remaining = 160 * 1024
        names.each_with_object({}) do |name, result|
          break result if result.size >= 40

          uri = image(name)
          next unless uri && uri.bytesize <= MAX_ENTRY
          break result if uri.bytesize > remaining

          remaining -= uri.bytesize
          result[name] = uri
        end
      end

      private

      def image(name)
        return unless NAME.match?(name)

        path = resolve(name)
        return unless path

        mime = AvatarCache::MIME_BY_EXTENSION.fetch(File.extname(path).delete_prefix('.').downcase)
        bytes = read_image(path, mime)
        "data:#{mime};base64,#{[bytes].pack('m0')}" if bytes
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
        return unless url.start_with?('https://')

        ext = File.extname(URI.parse(url).path).delete_prefix('.').downcase
        return unless ext.empty? || AvatarCache::MIME_BY_EXTENSION.key?(ext)

        @downloader.store(name, url)
      end

      def read_image(path, mime)
        signature = SIGNATURES.fetch(mime)
        return unless signature.match?(File.binread(path, 12))

        bytes = image_bytes(path, mime)
        bytes if signature.match?(bytes)
      end

      def image_bytes(path, mime)
        if File.size(path) > 16_384 && %w[image/png image/jpeg].include?(mime) && File.executable?(SIPS)
          return resized(path)
        end

        File.binread(path) if File.size(path) <= MAX_ENTRY
      end

      def resized(path)
        Tempfile.create(['emoji', File.extname(path)]) do |file|
          FileUtils.cp(path, file.path)
          system(SIPS, '-Z', '64', file.path, out: File::NULL, err: File::NULL)
          File.binread(file.path) if File.size(file.path) <= MAX_ENTRY
        end
      end
    end
  end
end
