# frozen_string_literal: true

module Slk
  module Services
    # Sends file bytes to the one-time upload URL that files.getUploadURLExternal
    # returns. That URL is presigned, so the workspace token and cookie are
    # never sent with it; only an https URL on a Slack host is accepted, so a
    # tampered response cannot make slk post the file somewhere else.
    class UploadTransfer
      ALLOWED_HOST = /(\A|\.)slack\.com\z/
      TIMEOUTS = { open: 15, read: 120, write: 300 }.freeze
      NETWORK_ERRORS = [
        SocketError, IOError, Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::ECONNABORTED, Errno::EPIPE,
        Errno::EHOSTUNREACH, Errno::ETIMEDOUT, Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout,
        Net::HTTPBadResponse, OpenSSL::SSL::SSLError
      ].freeze

      def initialize(http_start: Net::HTTP.method(:start))
        @http_start = http_start
      end

      def post(url, bytes)
        uri = checked_uri(url)
        response = start(uri) { |http| http.request(build_request(uri, bytes)) }
        return if response.is_a?(Net::HTTPSuccess)

        raise ApiError.new("File upload failed: HTTP #{response.code}", code: :upload_failed)
      rescue *NETWORK_ERRORS => e
        raise ApiError.new("File upload failed: #{e.class}: #{e.message}", code: :upload_failed)
      end

      private

      def checked_uri(url)
        uri = URI.parse(url.to_s)
        return uri if uri.is_a?(URI::HTTPS) && uri.host.to_s.match?(ALLOWED_HOST)

        raise ApiError.new('Slack returned an upload URL that is not https on a slack.com host',
                           code: :invalid_upload_url)
      rescue URI::InvalidURIError
        raise ApiError.new('Slack returned an invalid upload URL', code: :invalid_upload_url)
      end

      def start(uri, &)
        @http_start.call(uri.host, uri.port, use_ssl: true, open_timeout: TIMEOUTS[:open],
                                             read_timeout: TIMEOUTS[:read], write_timeout: TIMEOUTS[:write], &)
      end

      def build_request(uri, bytes)
        request = Net::HTTP::Post.new(uri)
        request['Content-Type'] = 'application/octet-stream'
        request.body = bytes
        request
      end
    end
  end
end
