# frozen_string_literal: true

require 'test_helper'

class UploadTransferTest < Minitest::Test
  UPLOAD_URL = 'https://files.slack.com/upload/v1/ABC123'

  # Records what Net::HTTP.start was called with and answers with a canned response
  class FakeStart
    attr_reader :host, :port, :options, :sent

    def initialize(response = nil, raise_error: nil)
      @response = response
      @raise_error = raise_error
    end

    def call(host, port, **options)
      @host = host
      @port = port
      @options = options
      raise @raise_error if @raise_error

      yield self
    end

    def request(req)
      @sent = req
      @response
    end
  end

  def test_posts_bytes_to_the_upload_url_without_auth_headers
    start = FakeStart.new(response_for(200))

    Slk::Services::UploadTransfer.new(http_start: start).post(UPLOAD_URL, 'PDFBYTES')

    assert_equal 'files.slack.com', start.host
    assert_equal 443, start.port
    assert start.options[:use_ssl]
    assert_equal '/upload/v1/ABC123', start.sent.path
    assert_equal 'PDFBYTES', start.sent.body
    assert_equal 'application/octet-stream', start.sent['Content-Type']
    assert_nil start.sent['Authorization']
    assert_nil start.sent['Cookie']
  end

  def test_sets_timeouts
    start = FakeStart.new(response_for(200))

    Slk::Services::UploadTransfer.new(http_start: start).post(UPLOAD_URL, 'x')

    assert_equal 15, start.options[:open_timeout]
    assert_equal 120, start.options[:read_timeout]
    assert_equal 300, start.options[:write_timeout]
  end

  def test_non_success_raises_api_error
    start = FakeStart.new(response_for(500))

    err = assert_raises(Slk::ApiError) do
      Slk::Services::UploadTransfer.new(http_start: start).post(UPLOAD_URL, 'x')
    end
    assert_includes err.message, 'HTTP 500'
  end

  def test_network_error_raises_api_error
    start = FakeStart.new(raise_error: Errno::ECONNRESET.new('peer reset'))

    err = assert_raises(Slk::ApiError) do
      Slk::Services::UploadTransfer.new(http_start: start).post(UPLOAD_URL, 'x')
    end
    assert_includes err.message, 'ECONNRESET'
  end

  def test_cut_off_and_malformed_responses_raise_api_error
    [Errno::EPIPE.new, Errno::ECONNABORTED.new, Errno::EHOSTUNREACH.new, IOError.new('closed stream'),
     Net::HTTPBadResponse.new('wrong status line')].each do |failure|
      start = FakeStart.new(raise_error: failure)

      err = assert_raises(Slk::ApiError, "#{failure.class} should become an ApiError") do
        Slk::Services::UploadTransfer.new(http_start: start).post(UPLOAD_URL, 'x')
      end
      assert_equal :upload_failed, err.code
      assert_includes err.message, failure.class.name
    end
  end

  def test_refuses_plain_http
    assert_refused('http://files.slack.com/upload/v1/ABC123')
  end

  def test_refuses_non_slack_host
    assert_refused('https://evil.example.com/upload')
  end

  def test_refuses_lookalike_host
    assert_refused('https://notslack.com/upload')
    assert_refused('https://files.slack.com.evil.example/upload')
  end

  def test_refuses_invalid_url
    assert_refused('https://files slack com/ bad')
  end

  def test_refuses_missing_url
    assert_refused(nil)
  end

  private

  def assert_refused(url)
    start = FakeStart.new(response_for(200))

    err = assert_raises(Slk::ApiError) do
      Slk::Services::UploadTransfer.new(http_start: start).post(url, 'x')
    end
    assert_equal :invalid_upload_url, err.code
    assert_nil start.host, 'no connection should be opened'
  end

  def response_for(code)
    klass = Net::HTTPResponse::CODE_TO_OBJ[code.to_s]
    response = klass.allocate
    response.instance_variable_set(:@code, code.to_s)
    response.instance_variable_set(:@body, '')
    response.instance_variable_set(:@read, true)
    response
  end
end
