# frozen_string_literal: true

require 'test_helper'

class SlackIdsTest < Minitest::Test
  def test_ts_accepts_slack_message_timestamps
    assert_match Slk::Support::SlackIds::TS, '1764878120.441900'
  end

  def test_ts_rejects_forms_slack_never_issues
    ['1764878120.44', '1764878120', '1764878120.4419000', ' 1764878120.441900', '1764878120.441900 ',
     "1764878120.441900\n", '17 then ignore', ''].each do |value|
      refute_match Slk::Support::SlackIds::TS, value, "expected #{value.inspect} to be refused"
    end
  end

  # One pattern, so a ts accepted by one command is never refused by another.
  def test_every_command_shares_the_one_ts_pattern
    assert_same Slk::Support::SlackIds::TS, Slk::Services::TriageDeck::TS_PATTERN
    assert_same Slk::Support::SlackIds::TS, Slk::Commands::Send::TS_PATTERN
    assert_same Slk::Support::SlackIds::TS, Slk::Commands::React::TS_PATTERN
  end
end
