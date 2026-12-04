# frozen_string_literal: true

module Slk
  module Api
    # Wrapper for Slack reactions.* API endpoints
    class Reactions
      def initialize(api_client, workspace)
        @api = api_client
        @workspace = workspace
      end

      def add(channel:, timestamp:, name:)
        @api.post(@workspace, 'reactions.add', { channel: channel, timestamp: timestamp, name: name })
      end

      def remove(channel:, timestamp:, name:)
        @api.post(@workspace, 'reactions.remove', { channel: channel, timestamp: timestamp, name: name })
      end
    end
  end
end
