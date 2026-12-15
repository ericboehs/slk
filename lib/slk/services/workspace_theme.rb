# frozen_string_literal: true

module Slk
  module Services
    # Cache only validated colors, never the rest of the user's preferences.
    class WorkspaceTheme
      # Unknown named palettes are omitted so the renderer can use its own default.
      PALETTES = { 'aubergine' => '#4A154B', 'ocean' => '#303E4D' }.freeze

      def fetch(runner, workspace)
        colors = MetaCache.fetch(runner.cache_store, workspace, 'widget_theme', ttl: 86_400) do
          parse(runner.users_api(workspace).get_prefs.fetch('prefs', {})) || {}
        end
        colors unless colors.empty?
      rescue StandardError
        nil
      end

      def parse(prefs)
        custom = object(prefs['sidebar_theme_custom_values'])
        return custom_colors(custom) if custom

        palette = object(prefs['ia_theme'])&.dig('primary', 'palette')
        { 'bar' => PALETTES[palette] } if PALETTES.key?(palette)
      end

      private

      def object(value)
        value = JSON.parse(value) if value.is_a?(String)
        value if value.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end

      def custom_colors(data)
        colors = { 'bar' => data['top_nav_bg'] || data['column_bg'],
                   'barText' => data['top_nav_text'] || data['text_color'],
                   'accent' => data['active_item'] || data['badge'] }.transform_values { |value| hex(value) }.compact
        colors if colors['bar']
      end

      def hex(value)
        digits = value.to_s.delete_prefix('#').upcase
        return unless digits.match?(/\A(?:[A-F0-9]{3}|[A-F0-9]{6})\z/)

        digits = digits.chars.map { |digit| digit * 2 }.join if digits.size == 3
        "##{digits}"
      end
    end
  end
end
