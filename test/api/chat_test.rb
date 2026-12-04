# frozen_string_literal: true

require 'test_helper'

class ChatApiTest < Minitest::Test
  def setup
    @mock_client = MockApiClient.new
    @workspace = Slk::Models::Workspace.new(name: 'oddball', token: 'xoxc-test', cookie: 'xoxd-test')
    @api = Slk::Api::Chat.new(@mock_client, @workspace)
  end

  def test_post_message_channel_only
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878120.441900' })

    res = @api.post_message(channel: 'C123', text: 'hello')

    assert_equal '1764878120.441900', res['ts']
    call = @mock_client.calls.last
    assert_equal 'chat.postMessage', call[:method]
    assert_equal({ channel: 'C123', text: 'hello' }, call[:params])
  end

  def test_post_message_with_thread_and_broadcast
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878121.000001' })

    @api.post_message(channel: 'C123', text: 'reply', thread_ts: '1764878120.441900', reply_broadcast: true)

    call = @mock_client.calls.last
    assert_equal(
      { channel: 'C123', text: 'reply', thread_ts: '1764878120.441900', reply_broadcast: true },
      call[:params]
    )
  end

  def test_post_message_ignores_broadcast_without_thread
    @mock_client.stub('chat.postMessage', { 'ok' => true, 'ts' => '1764878121.000001' })

    @api.post_message(channel: 'C123', text: 'plain', reply_broadcast: true)

    call = @mock_client.calls.last
    assert_equal({ channel: 'C123', text: 'plain' }, call[:params])
  end
end
