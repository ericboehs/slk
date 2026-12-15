# frozen_string_literal: true

module Slk
  module Services
    # One pass preserves Slack entities and code, tracking custom emoji in reading order.
    class EmojiInliner
      NAME = /[a-z0-9_+'-]{1,100}/
      TOKEN = %r{```.*?(?:```|\z)|`[^`\n]*`|<[^>\n]*>|https?://\S+|:(#{NAME}):(?::skin-tone-([2-6]):)?}m
      attr_reader :names

      def initialize
        # Terminal approximations for workspace emoji should remain image candidates.
        custom = %w[party-blob blob-wave brb away].to_h { |name| [name, true] }
        @lookup = Formatters::EmojiReplacer.new(custom_emoji: custom)
        @names = Set.new
      end

      def replace(text)
        text.gsub(TOKEN) do |token|
          name, tone = Regexp.last_match.captures
          name ? convert(token, name, tone) : token
        end
      end

      def reaction(name)
        replace(":#{name}:")
      end

      private

      def convert(token, name, tone)
        char = @lookup.lookup_emoji(name)
        unless char
          names << name
          return token
        end
        return char unless tone

        char.sub(/\A(.)\uFE0F?/, "\\1#{(0x1F3F9 + tone.to_i).chr(Encoding::UTF_8)}")
      end
    end
  end
end
