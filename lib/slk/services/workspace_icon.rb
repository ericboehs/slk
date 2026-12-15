# frozen_string_literal: true

module Slk
  module Services
    # Team icons use the same restricted downloader and atomic image cache as avatars.
    class WorkspaceIcon < AvatarCache
      def build(team)
        icon = team['icon'] || {}
        return if icon['image_default']

        id = team['id']
        cached = cached_path(id)
        stale = cached && File.mtime(cached) < Time.now - (7 * 86_400)
        path = fetch(icon, id, refresh: stale)
        data_uri(path) if path && File.size(path) <= 65_536
      rescue StandardError
        nil
      end

      private

      def valid_user_id?(id)
        id.to_s.match?(/\AT[A-Z0-9]+\z/)
      end

      def avatar_path(id, ext)
        File.join(images_dir, "team-#{id}.#{ext}")
      end

      def avatar_url(icon, _id)
        icon['image_88'] || icon['image_68'] || icon['image_44']
      end
    end
  end
end
