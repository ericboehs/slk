# frozen_string_literal: true

require 'test_helper'

class ReactionsApiTest < Minitest::Test
  def setup
    @mock_client = MockApiClient.new
    @workspace = Slk::Models::Workspace.new(name: 'oddball', token: 'xoxc-test', cookie: 'xoxd-test')
    @api = Slk::Api::Reactions.new(@mock_client, @workspace)
  end

  def test_add_reaction
    @mock_client.stub('reactions.add', { 'ok' => true })

    res = @api.add(channel: 'C123', timestamp: '1764878120.441900', name: 'eyes')

    assert res['ok']
    call = @mock_client.calls.last
    assert_equal 'reactions.add', call[:method]
    assert_equal({ channel: 'C123', timestamp: '1764878120.441900', name: 'eyes' }, call[:params])
  end

  def test_remove_reaction
    @mock_client.stub('reactions.remove', { 'ok' => true })

    res = @api.remove(channel: 'C123', timestamp: '1764878120.441900', name: 'eyes')

    assert res['ok']
    call = @mock_client.calls.last
    assert_equal 'reactions.remove', call[:method]
    assert_equal({ channel: 'C123', timestamp: '1764878120.441900', name: 'eyes' }, call[:params])
  end
end
