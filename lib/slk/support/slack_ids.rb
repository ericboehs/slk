# frozen_string_literal: true

module Slk
  module Support
    # The shapes Slack itself uses for the ids this CLI puts into prompts,
    # permalinks and API calls. Every command that validates one uses these,
    # so a value that passes one command cannot be refused by another.
    module SlackIds
      # A message ts: unix seconds, a dot, then Slack's six-digit counter.
      TS = /\A\d{10}\.\d{6}\z/
    end
  end
end
