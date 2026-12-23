# frozen_string_literal: true

module Slk
  module Api
    # Wrapper for Slack's external file upload flow (files.upload is retired):
    # ask for an upload URL, send the bytes there, then complete the upload
    # into a conversation.
    class Files
      def initialize(api_client, workspace, transfer: Services::UploadTransfer.new)
        @api = api_client
        @workspace = workspace
        @transfer = transfer
      end

      UPLOAD_OPTIONS = %i[title thread_ts initial_comment].freeze

      # options: title (default: filename), thread_ts, initial_comment.
      # Returns the completeUploadExternal response; the file id is under files[0].id
      def upload(bytes:, filename:, channel_id:, **options)
        unknown = options.keys - UPLOAD_OPTIONS
        raise ArgumentError, "unknown upload option(s): #{unknown.join(', ')}" unless unknown.empty?

        target = get_upload_url(filename: filename, length: bytes.bytesize)
        @transfer.post(target['upload_url'], bytes)
        complete_after_transfer(target['file_id'], filename, channel_id, options)
      end

      def get_upload_url(filename:, length:)
        @api.post_form(@workspace, 'files.getUploadURLExternal', filename: filename, length: length.to_s)
      end

      def complete_upload(file_id:, title:, channel_id:, thread_ts: nil, initial_comment: nil)
        params = { files: JSON.generate([{ id: file_id, title: title }]), channel_id: channel_id }
        params[:thread_ts] = thread_ts if thread_ts
        params[:initial_comment] = initial_comment if initial_comment && !initial_comment.empty?
        @api.post_form(@workspace, 'files.completeUploadExternal', params)
      end

      private

      # By now the bytes are on Slack's side. If sharing them fails, the file is
      # left uploaded but unshared, so say which file instead of failing quietly.
      def complete_after_transfer(file_id, filename, channel_id, options)
        complete_upload(file_id: file_id, title: options[:title] || filename, channel_id: channel_id,
                        thread_ts: options[:thread_ts], initial_comment: options[:initial_comment])
      rescue ApiError => e
        raise ApiError.new("#{filename} was uploaded as #{file_id} but not shared: #{e.message}", code: e.code)
      end
    end
  end
end
