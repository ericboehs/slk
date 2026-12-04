# frozen_string_literal: true

module Slk
  module Api
    # Wrapper for Slack chat.* API endpoints
    class Chat
      def initialize(api_client, workspace)
        @api = api_client
        @workspace = workspace
      end

      def post_message(channel:, text:, thread_ts: nil, reply_broadcast: false)
        params = { channel: channel, text: text }
        params[:thread_ts] = thread_ts if thread_ts
        params[:reply_broadcast] = true if reply_broadcast && thread_ts
        @api.post(@workspace, 'chat.postMessage', params)
      end
    end
  end
end
