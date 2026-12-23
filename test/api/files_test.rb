# frozen_string_literal: true

require 'test_helper'

class FilesApiTest < Minitest::Test
  # Stands in for UploadTransfer and records the post
  class FakeTransfer
    attr_reader :posts

    def initialize
      @posts = []
    end

    def post(url, bytes)
      @posts << [url, bytes]
    end
  end

  def setup
    @mock_client = MockApiClient.new
    @workspace = Slk::Models::Workspace.new(name: 'acme', token: 'xoxc-test', cookie: 'xoxd-test')
    @transfer = FakeTransfer.new
    @api = Slk::Api::Files.new(@mock_client, @workspace, transfer: @transfer)
    @mock_client.stub('files.getUploadURLExternal',
                      { 'ok' => true, 'upload_url' => 'https://files.slack.com/upload/v1/X', 'file_id' => 'F123' })
    @mock_client.stub('files.completeUploadExternal', { 'ok' => true, 'files' => [{ 'id' => 'F123' }] })
  end

  def test_upload_runs_the_three_steps_in_order
    res = @api.upload(bytes: 'PDFBYTES', filename: 'guide.pdf', channel_id: 'D123')

    assert_equal 'F123', res.dig('files', 0, 'id')
    assert_equal(%w[files.getUploadURLExternal files.completeUploadExternal], @mock_client.calls.map { |c| c[:method] })
    assert_equal({ filename: 'guide.pdf', length: '8' }, @mock_client.calls.first[:params])
    assert_equal [['https://files.slack.com/upload/v1/X', 'PDFBYTES']], @transfer.posts
  end

  def test_upload_completes_with_title_defaulting_to_filename
    @api.upload(bytes: 'x', filename: 'guide.pdf', channel_id: 'D123')

    params = @mock_client.calls.last[:params]
    assert_equal 'D123', params[:channel_id]
    assert_equal [{ 'id' => 'F123', 'title' => 'guide.pdf' }], JSON.parse(params[:files])
    refute params.key?(:thread_ts)
    refute params.key?(:initial_comment)
  end

  def test_upload_passes_title_thread_and_comment
    @api.upload(bytes: 'x', filename: 'guide.pdf', channel_id: 'C123', title: 'The guide',
                thread_ts: '1764878120.441900', initial_comment: 'Here it is')

    params = @mock_client.calls.last[:params]
    assert_equal [{ 'id' => 'F123', 'title' => 'The guide' }], JSON.parse(params[:files])
    assert_equal '1764878120.441900', params[:thread_ts]
    assert_equal 'Here it is', params[:initial_comment]
  end

  def test_empty_comment_is_left_out
    @api.complete_upload(file_id: 'F1', title: 't', channel_id: 'C1', initial_comment: '')

    refute @mock_client.calls.last[:params].key?(:initial_comment)
  end

  def test_length_counts_bytes_not_characters
    @api.get_upload_url(filename: 'n.txt', length: 'héllo'.bytesize)

    assert_equal '6', @mock_client.calls.last[:params][:length]
  end

  def test_failed_url_request_stops_before_transfer
    @mock_client.stub('files.getUploadURLExternal', Slk::ApiError.new('not_allowed', code: :not_allowed))

    assert_raises(Slk::ApiError) { @api.upload(bytes: 'x', filename: 'a.pdf', channel_id: 'D1') }
    assert_empty @transfer.posts
    assert_equal 1, @mock_client.calls.size
  end

  def test_failed_transfer_does_not_complete
    failing = Object.new
    failing.define_singleton_method(:post) { |_url, _bytes| raise Slk::ApiError.new('boom', code: :upload_failed) }
    api = Slk::Api::Files.new(@mock_client, @workspace, transfer: failing)

    assert_raises(Slk::ApiError) { api.upload(bytes: 'x', filename: 'a.pdf', channel_id: 'D1') }
    assert_equal(%w[files.getUploadURLExternal], @mock_client.calls.map { |c| c[:method] })
  end

  def test_unknown_upload_option_raises_before_any_call
    err = assert_raises(ArgumentError) do
      @api.upload(bytes: 'x', filename: 'a.pdf', channel_id: 'D1', comment: 'typo for initial_comment')
    end
    assert_includes err.message, 'comment'
    assert_empty @mock_client.calls
  end

  def test_default_transfer_is_upload_transfer
    api = Slk::Api::Files.new(@mock_client, @workspace)

    assert_instance_of Slk::Services::UploadTransfer, api.instance_variable_get(:@transfer)
  end

  def test_failed_complete_names_the_uploaded_but_unshared_file
    @mock_client.stub('files.completeUploadExternal', Slk::ApiError.new('channel_not_found', code: :channel_not_found))

    err = assert_raises(Slk::ApiError) { @api.upload(bytes: 'x', filename: 'a.pdf', channel_id: 'D1') }
    assert_includes err.message, 'F123'
    assert_includes err.message, 'not shared'
    assert_includes err.message, 'channel_not_found'
    assert_equal :channel_not_found, err.code
    assert_equal 1, @transfer.posts.size
  end
end
