# frozen_string_literal: true

module Slk
  module Support
    # Parses Slack message URLs into workspace, channel, and timestamp
    class SlackUrlParser
      # Patterns for Slack URLs
      # Channel IDs: C=channel, G=group DM, D=direct message
      URL_PATTERNS = [
        # https://workspace.slack.com/archives/C123ABC/p1234567890123456
        %r{https?://([^.]+)\.slack\.com/archives/([CDG][A-Z0-9]+)/p([^/?#\s]+)
           (?:\?(?:[^&#\s]*&)*?thread_ts=([^&#\s]*))?}x,
        # https://workspace.slack.com/archives/C123ABC (no message)
        %r{https?://([^.]+)\.slack\.com/archives/([CDG][A-Z0-9]+)/?$}
      ].freeze

      Result = Data.define(:workspace, :channel_id, :msg_ts, :thread_ts) do
        def message?
          !msg_ts.nil?
        end

        def thread?
          !thread_ts.nil?
        end

        # Returns the thread parent timestamp if this URL points to a threaded message.
        # Use this when fetching thread replies - pass this as the thread_ts parameter.
        # Returns nil if the URL does not contain a thread_ts query parameter.
        def ts
          thread_ts
        end
      end

      def parse(input)
        return nil unless input.to_s.include?('slack.com')

        URL_PATTERNS.each do |pattern|
          match = input.match(pattern)
          return build_result(match) if match
        end

        nil
      end

      def slack_url?(input)
        input.to_s.include?('slack.com/archives')
      end

      private

      def build_result(match)
        msg_ts = format_ts(match[3])
        validate_ts!(msg_ts, 'message', "p#{match[3]}") if msg_ts
        validate_ts!(match[4], 'thread') if match[4]

        Result.new(
          workspace: match[1],
          channel_id: match[2],
          msg_ts: msg_ts,
          thread_ts: match[4]
        )
      end

      def validate_ts!(timestamp, kind, raw = timestamp)
        return if timestamp.match?(SlackIds::TS)

        raise UsageError, "Invalid #{kind} timestamp '#{raw}'. Expected Slack ts like 1764878120.441900."
      end

      # Convert Slack URL timestamp format to API format
      # URL: p1234567890123456 -> API: 1234567890.123456
      def format_ts(url_ts)
        return nil unless url_ts

        return url_ts if url_ts.length <= 6

        "#{url_ts[0..-7]}.#{url_ts[-6..]}"
      end
    end
  end
end
