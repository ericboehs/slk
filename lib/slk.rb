# frozen_string_literal: true

require 'net/http'
require 'uri'
require 'json'
require 'fileutils'
require 'optparse'
require 'time'
require 'date'
require 'io/console'

# Slack CLI - A command-line interface for Slack
module Slk
  class Error < StandardError; end

  # The invocation itself was wrong (a flag with no value, an unparseable
  # time). The message is written for the user and is printed verbatim, with
  # no "Error type:" label, because there is no internal fault to report.
  class UsageError < Error; end

  # A time or range the user typed that cannot be understood. Separate from
  # UsageError so callers can rescue *only* malformed input: a blanket
  # `rescue ArgumentError` around a parse call also swallows arity and range
  # errors from the code itself and presents them as if the user mistyped.
  class TimeFormatError < UsageError; end

  # Errors from any Slack-API-shaped failure: HTTP errors, network errors,
  # logical Slack errors (user_not_found, missing_scope, etc.), JSON parse
  # failures. The optional `code` symbol lets callers match specific cases
  # (e.g. `e.code == :user_not_found`) without parsing message strings.
  #
  # Codes used:
  #   :network_error, :http_error, :unauthorized, :invalid_json,
  #   :ratelimited, plus any literal Slack `error` value (`:user_not_found`,
  #   `:missing_scope`, `:account_inactive`, etc.).
  class ApiError < Error
    attr_reader :code

    def initialize(message, code: nil)
      super(message)
      @code = code
    end
  end

  # Slack rate-limit error. Carries Retry-After in seconds when present.
  class RateLimitError < ApiError
    attr_reader :retry_after

    def initialize(message, retry_after: nil)
      super(message, code: :ratelimited)
      @retry_after = retry_after
    end
  end

  class ConfigError < Error; end
  class EncryptionError < Error; end
  class TokenStoreError < Error; end
  class WorkspaceNotFoundError < ConfigError; end
  class PresetNotFoundError < ConfigError; end

  autoload :VERSION, 'slk/version'
  autoload :CLI, 'slk/cli'
  autoload :Runner, 'slk/runner'

  # Data models for Slack entities
  module Models
    autoload :Duration, 'slk/models/duration'
    autoload :Workspace, 'slk/models/workspace'
    autoload :Status, 'slk/models/status'
    autoload :ScheduledStatus, 'slk/models/scheduled_status'
    autoload :DndState, 'slk/models/dnd_state'
    autoload :StatusSnapshot, 'slk/models/status_snapshot'
    autoload :Message, 'slk/models/message'
    autoload :Reaction, 'slk/models/reaction'
    autoload :User, 'slk/models/user'
    autoload :Channel, 'slk/models/channel'
    autoload :Preset, 'slk/models/preset'
    autoload :Deactivation, 'slk/models/deactivation'
    autoload :Tenure, 'slk/models/tenure'
    autoload :SearchResult, 'slk/models/search_result'
    autoload :SavedItem, 'slk/models/saved_item'
    autoload :Huddle, 'slk/models/huddle'
    autoload :HuddleParticipant, 'slk/models/huddle'
    autoload :WorkspaceHuddles, 'slk/models/huddle'
    autoload :Profile, 'slk/models/profile'
    autoload :ProfileField, 'slk/models/profile_field'
  end

  # Application services for configuration, caching, and API communication
  module Services
    autoload :ApiClient, 'slk/services/api_client'
    autoload :Configuration, 'slk/services/configuration'
    autoload :TokenStore, 'slk/services/token_store'
    autoload :TokenLoader, 'slk/services/token_loader'
    autoload :TokenSaver, 'slk/services/token_saver'
    autoload :CacheStore, 'slk/services/cache_store'
    autoload :PresetStore, 'slk/services/preset_store'
    autoload :Encryption, 'slk/services/encryption'
    autoload :ReactionEnricher, 'slk/services/reaction_enricher'
    autoload :GemojiSync, 'slk/services/gemoji_sync'
    autoload :EmojiDownloader, 'slk/services/emoji_downloader'
    autoload :FileDownloader, 'slk/services/file_downloader'
    autoload :UploadTransfer, 'slk/services/upload_transfer'
    autoload :AvatarCache, 'slk/services/avatar_cache'
    autoload :EmojiSearcher, 'slk/services/emoji_searcher'
    autoload :ActivityEnricher, 'slk/services/activity_enricher'
    autoload :UnreadMarker, 'slk/services/unread_marker'
    autoload :TargetResolver, 'slk/services/target_resolver'
    autoload :SetupWizard, 'slk/services/setup_wizard'
    autoload :UserLookup, 'slk/services/user_lookup'
    autoload :UserMatcher, 'slk/services/user_matcher'
    autoload :UserPicker, 'slk/services/user_picker'
    autoload :WhoTargetResolver, 'slk/services/who_target_resolver'
    autoload :MessageResolver, 'slk/services/message_resolver'
    autoload :ProfileBuilder, 'slk/services/profile_builder'
    autoload :ProfileResolver, 'slk/services/profile_resolver'
    autoload :MetaCache, 'slk/services/meta_cache'
    autoload :DeactivationScanner, 'slk/services/deactivation_scanner'
    autoload :StartDateLookup, 'slk/services/start_date_lookup'
    autoload :StartDateField, 'slk/services/start_date_field'
    autoload :SearchPages, 'slk/services/search_pages'
    autoload :SentConversations, 'slk/services/sent_conversations'
    autoload :SentChanges, 'slk/services/sent_changes'
    autoload :SentChannelLabel, 'slk/services/sent_channel_label'
    autoload :HuddleScanner, 'slk/services/huddle_scanner'
    autoload :HuddleFetch, 'slk/services/huddle_fetch'
    autoload :HuddleState, 'slk/services/huddle_state'
    autoload :HuddleRoom, 'slk/services/huddle_room'
    autoload :HuddleRoomEnricher, 'slk/services/huddle_room_enricher'
    autoload :PooledFanout, 'slk/services/pooled_fanout'
    autoload :WorkspaceFanout, 'slk/services/workspace_fanout'
    autoload :HuddleChannelLabel, 'slk/services/huddle_channel_label'
    autoload :GroupDmLabel, 'slk/services/group_dm_label'
    autoload :ChannelLookup, 'slk/services/channel_lookup'
    autoload :CustomEmojiData, 'slk/services/custom_emoji_data'
    autoload :EmojiInliner, 'slk/services/emoji_inliner'
    autoload :ThreadWidget, 'slk/services/thread_widget'
    autoload :WorkspaceIcon, 'slk/services/workspace_icon'
    autoload :WorkspaceTheme, 'slk/services/workspace_theme'
    autoload :TriageDeck, 'slk/services/triage_deck'
    autoload :ThreadSubscription, 'slk/services/thread_subscription'
  end

  # Output formatters for messages, durations, and emoji
  module Formatters
    autoload :Output, 'slk/formatters/output'
    autoload :MarkdownOutput, 'slk/formatters/markdown_output'
    autoload :DurationFormatter, 'slk/formatters/duration_formatter'
    autoload :MentionReplacer, 'slk/formatters/mention_replacer'
    autoload :EmojiReplacer, 'slk/formatters/emoji_replacer'
    autoload :MessageFormatter, 'slk/formatters/message_formatter'
    autoload :ReactionFormatter, 'slk/formatters/reaction_formatter'
    autoload :JsonMessageFormatter, 'slk/formatters/json_message_formatter'
    autoload :JsonStatusFormatter, 'slk/formatters/json_status_formatter'
    autoload :ActivityFormatter, 'slk/formatters/activity_formatter'
    autoload :AttachmentFormatter, 'slk/formatters/attachment_formatter'
    autoload :BlockFormatter, 'slk/formatters/block_formatter'
    autoload :SearchFormatter, 'slk/formatters/search_formatter'
    autoload :SentFormatter, 'slk/formatters/sent_formatter'
    autoload :SavedItemFormatter, 'slk/formatters/saved_item_formatter'
    autoload :TextProcessor, 'slk/formatters/text_processor'
    autoload :ProfileFormatter, 'slk/formatters/profile_formatter'
    autoload :ProfileFieldRenderer, 'slk/formatters/profile_field_renderer'
    autoload :ProfileRows, 'slk/formatters/profile_rows'
    autoload :HuddleFormatter, 'slk/formatters/huddle_formatter'
    autoload :DeactivationFormatter, 'slk/formatters/deactivation_formatter'
    autoload :DeactivationCsv, 'slk/formatters/deactivation_csv'
    autoload :CsvWriter, 'slk/formatters/csv_writer'
  end

  # CLI commands implementing user-facing functionality
  module Commands
    autoload :Base, 'slk/commands/base'
    autoload :WriteConfirmation, 'slk/commands/write_confirmation'
    autoload :Send, 'slk/commands/send'
    autoload :React, 'slk/commands/react'
    autoload :Upload, 'slk/commands/upload'
    autoload :Status, 'slk/commands/status'
    autoload :Presence, 'slk/commands/presence'
    autoload :Dnd, 'slk/commands/dnd'
    autoload :Messages, 'slk/commands/messages'
    autoload :Thread, 'slk/commands/thread'
    autoload :Unread, 'slk/commands/unread'
    autoload :Catchup, 'slk/commands/catchup'
    autoload :Activity, 'slk/commands/activity'
    autoload :Search, 'slk/commands/search'
    autoload :Sent, 'slk/commands/sent'
    autoload :Preset, 'slk/commands/preset'
    autoload :Workspaces, 'slk/commands/workspaces'
    autoload :Cache, 'slk/commands/cache'
    autoload :Emoji, 'slk/commands/emoji'
    autoload :Config, 'slk/commands/config'
    autoload :Help, 'slk/commands/help'
    autoload :Later, 'slk/commands/later'
    autoload :Debug, 'slk/commands/debug'
    autoload :Who, 'slk/commands/who'
    autoload :Avatar, 'slk/commands/avatar'
    autoload :Huddles, 'slk/commands/huddles'
    autoload :Org, 'slk/commands/org'
    autoload :Deactivations, 'slk/commands/deactivations'
  end

  # Thin wrappers around Slack API endpoints
  module Api
    autoload :Users, 'slk/api/users'
    autoload :Conversations, 'slk/api/conversations'
    autoload :Dnd, 'slk/api/dnd'
    autoload :Emoji, 'slk/api/emoji'
    autoload :Client, 'slk/api/client'
    autoload :Bots, 'slk/api/bots'
    autoload :Threads, 'slk/api/threads'
    autoload :Usergroups, 'slk/api/usergroups'
    autoload :Activity, 'slk/api/activity'
    autoload :Search, 'slk/api/search'
    autoload :Saved, 'slk/api/saved'
    autoload :CustomStatus, 'slk/api/custom_status'
    autoload :Team, 'slk/api/team'
    autoload :Huddles, 'slk/api/huddles'
    autoload :Chat, 'slk/api/chat'
    autoload :Files, 'slk/api/files'
    autoload :Reactions, 'slk/api/reactions'
  end

  # Utility classes for paths, parsing, and helpers
  module Support
    autoload :XdgPaths, 'slk/support/xdg_paths'
    autoload :SlackUrlParser, 'slk/support/slack_url_parser'
    autoload :SlackIds, 'slk/support/slack_ids'
    autoload :InlineImages, 'slk/support/inline_images'
    autoload :AttachmentFetching, 'slk/support/attachment_fetching'
    autoload :ImagePreview, 'slk/support/image_preview'
    autoload :HelpFormatter, 'slk/support/help_formatter'
    autoload :ErrorLogger, 'slk/support/error_logger'
    autoload :UserResolver, 'slk/support/user_resolver'
    autoload :GroupDmName, 'slk/support/group_dm_name'
    autoload :TextWrapper, 'slk/support/text_wrapper'
    autoload :InteractivePrompt, 'slk/support/interactive_prompt'
    autoload :DateParser, 'slk/support/date_parser'
    autoload :CheckInTime, 'slk/support/check_in_time'
    autoload :DecimalTimestamp, 'slk/support/decimal_timestamp'
    autoload :TimeParser, 'slk/support/time_parser'
    autoload :TimeRangeParser, 'slk/support/time_range_parser'
  end
end
