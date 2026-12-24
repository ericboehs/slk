# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- `slk upload` works on Windows again. The file was opened with a flag that means write-only there, so every upload failed with "not opened for reading".
- The `slk send` preview escapes control characters in the message, as `slk upload` does, and both now escape invisible direction and zero-width characters too. The "Uploaded ..." line escapes the file name.
- `slk send`, `slk react` and `slk upload` refuse `--quiet` without `--yes`. The preview and the prompt were hidden, but the command still waited for an answer.

## [0.18.0] - 2026-12-22

### Added

- `slk upload <target> <file> [<comment>]` uploads a file to a channel, DM or thread, with an optional comment. It takes the same targets as `slk send` (a message URL uploads into its thread), plus `--title`, `--thread`, `--dry-run`, `--json` and `-w`. It asks before uploading (`--yes` off a terminal) and uses Slack's external upload flow. The bytes go to the one-time upload URL without your token, and only an https `slack.com` upload URL is accepted. Empty files and files over 1 GB are refused before any API call.

- `slk thread <url> --widget` prints a read-only `slack-thread` canvas spec for a post or its whole thread, including a direct reply target, reactions and inline images. Add `--no-media` to omit images and theme.

- `slk unread --deck` prints a triage-deck canvas widget as one JSON document (`{"type":"triage-deck","title":"slk unread","items":[...]}`) with one item per unread channel, DM, group DM and thread, newest first. Each item has the title, author, cached avatar, latest message as `summary`, the last five messages as `body`, and a Slack permalink. Channel and DM items carry `Mark read` and `Draft reply` actions; a thread item carries only `Draft reply`, because a mark read without a thread would clear its whole parent channel. `-n N` sets the messages read per conversation (1-5, default 5) and `-w NAME` limits it to one workspace. Read-only: it never marks anything read, and `--deck clear` is refused. The reply prompts name the target by channel id, workspace and thread, never by the label the other side chose.

### Changed

- `send --thread`, `react` and `thread_ts` in Slack message URLs now require ten digits, a dot and six digits (for example `1234567890.123456`). Message URLs also require a 16-digit message timestamp after `p`.

### Fixed

- `slk avatar` writes the image in binary mode. Under `Encoding.default_internal = UTF-8` (set by `bin/slk`) every PNG failed with "\x89 from ASCII-8BIT to UTF-8" and left a `.tmp` file in the image cache; an encoding error now also cleans up its temp file.

## [0.17.0] - 2026-12-08

### Added

- `slk send <target> [<message>]` posts a message to a channel, DM, group DM, or thread (`--thread`, `--broadcast`, `--stdin`, `--dry-run`, `--yes`). Targets accept `#channel`, `@user`, channel IDs, or Slack message URLs (parsing the thread automatically). Prompts for confirmation unless `--yes` is passed; `--stdin` requires `--yes` unless `--dry-run`.
- `slk react <target> [<ts>] <emoji>` adds or removes (`--remove`) an emoji reaction on a message (`--dry-run`, `--yes`), accepting Slack message URLs, Slack names, or common Unicode emoji (`🎉`, `👀`, `❤️`, `🤔`, `👍`, `👎`, `🚶`, …) mapped to Slack's canonical names.
- `slk avatar [user...]` caches a user's Slack avatar in `~/.cache/slk/images/avatar-<USER_ID>.<ext>` and prints the path, so a widget or a second call can reuse it. Targets resolve like `slk who` (user ID, `@handle`, or name; no target means you). `--refresh` downloads again, `--data-uri` prints a `data:image/...;base64` URI, and `--json` adds the mime type, size, and whether the file was already cached. Downloads stream with a size cap, pin the resolved public IP, refuse non-public hosts/redirects, and never read or write through symlinks.
- `slk unread --json` gives each channel, DM and group DM its `latest` (newest message ts) and `last_read`, so a poller can tell a new message from one it has seen even when the mention count stays the same.
- `slk unread --json` adds `threads` (`{"unread": bool, "mentions": n}`, from `client.counts`) and `activity` (the activity-feed kinds with an unread count, such as `message_reaction`, `thread_v2` or `bot_dm_bundle`). A poller can watch this one cheap call and fetch `slk activity` or messages only when something changed.

### Fixed

- `slk unread` shows a channel's name, not its ID, when the channel isn't in the cache yet, as with one you were added to since slk last listed channels. The name is looked up with `conversations.info` and cached, so each channel costs one lookup. `slk unread --json` includes the looked-up `name` too. A channel whose lookup fails still shows its ID.
- Config, cache, preset, token, and emoji files are always read and written as UTF-8 regardless of `LANG`, preventing `Encoding::InvalidByteSequenceError` on non-UTF-8 locales.

## [0.16.0] - 2026-10-29

### Added

- `slk debug huddle <call id|user>` (hidden command) prints the raw `huddles.get` response. A user is resolved to the call in their profile's `huddle_state_call_id`.

### Fixed

- `slk huddles` and `slk who` show the huddle's channel again. Slack stopped sending `huddle_state_channel_id` on profiles, so every huddle read "channel unknown". The call id is now looked up with `huddles.get`, which also adds Slack Connect guests missing from `users.list`. Huddles in conversations you can't see still show "channel unknown". Room and guest-name lookups run on four connections per workspace, about 3× faster than one at a time.

## [0.15.0] - 2026-10-13

### Added

- Named group DMs ("named chats") show under their name, such as `#project alpha`, in `slk search`, `slk sent` (header and JSON `channel_label`), and `slk huddles`. Before, search showed `<@project alpha>`, sent listed the members, and huddles showed `group DM`. Slack reports these as `is_mpim` with `properties.has_custom_mpdm_name`. Search results carry no `properties`, so a group DM whose name is not an `mpdm-*` slug also counts as named. These commands don't cache a named group DM by name, because a chat can be renamed or share a name with a real channel.
- `slk debug channel <id|url|#name>` (hidden command) prints the raw `conversations.info` response.

### Fixed

- `slk unread` and `slk catchup` now show group DMs. Slack lists them under `mpims` in `client.counts`, and both commands only read `ims` and `channels`, so a group DM's unreads never appeared. A named group DM is headed by its name (`#project alpha`); any other by the people in it besides you (`@Ada Lovelace, Grace Hopper`). A muted group DM is skipped like a muted channel unless `--muted` is passed. `slk unread --json` adds a `group_dms` array of `{id, mentions, label}`.
- `slk unread clear` and `slk catchup --batch` now mark group DMs read, and their summaries count them ("Cleared 2 DMs, 1 group DMs, 5 channels and 3 threads"). `unread clear` also reports DMs, which it marked but did not count.
- Thread headers in `slk unread` and `slk catchup` show a group DM the same way: `#project alpha` for a named one, `@Ada Lovelace, Grace Hopper` for others. Before, they showed the raw `#mpdm-ada--eric--grace-1` slug, and cached it. A slug that other commands already cached is ignored.
- `slk activity` shows a group DM as `#project alpha` when it is named and `@Ada Lovelace, Grace Hopper` otherwise, in text and in `--json` `channel_name`. Before, it showed and cached the raw `#mpdm-…` slug. Legacy `G…` conversations now show their real name too; they read "Group DM" only when Slack won't say what they are.
- `slk messages --json` and `slk thread --json` fill `channel_name` from one `conversations.info` lookup when the name isn't cached: `project alpha` for a named group DM, `@Ada Lovelace, Grace Hopper` for others, never the `mpdm-…` slug. DMs and `--no-names` still use the cache only. `slk thread subscribe` and `unsubscribe` name the conversation the same way.
- `slk messages "#name"`, `slk unread clear "#name"`, and `slk debug channel "#name"` now find named group DMs (`slk messages "#project alpha"`) and any channel you belong to. Lookup pages through `users.conversations` (channels, private channels, and group DMs; archived excluded) and matches names without regard to case. Before, it read one page of `conversations.list`, which Slack caps at 100 channels and which leaves out group DMs. A channel wins over a named group DM with the same name. Public channels you have not joined still fall back to that one page.
- The channel cache no longer stores group DM `mpdm-*` slugs. These are Slack's internal names, not names anyone types. Slugs cached by older versions are ignored when names are read, and dropped the next time the cache is written. `slk activity` and channel mentions in messages also stop caching named group DMs by name, the same as `slk huddles`.
- Writing to the channel cache before reading from it no longer replaces the file with just the new entry.
- `slk unread` no longer prints "No unread messages" after listing unread DMs when no channel is unread.
- `slk unread clear "#general"` printed "Marked ##general"; it now prints one `#`.

## [0.14.0] - 2026-10-09

### Added

- `slk huddles` lists active huddles. Slack has no huddle list, so it reads `huddle_state` from `users.list` and groups people who share a `huddle_state_call_id`. Channel names are filled in when Slack sends a channel id. Primary workspace by default; `--all` scans every workspace at the same time, each on its own connection, and drops people who are not in a huddle as each page arrives. `--json` prints the call id, channel, and participants.
- Slack API responses are requested gzip-compressed. A `users.list` page is the bulk of a huddle scan, and compression is the difference between a large JSON document and a fraction of that on the wire.
- `slk who` shows huddle state. The profile cache is an hour old, so the state is read live from `users.info` and the cached copy is ignored. `default_unset` is omitted. A channel name is added when Slack sends a channel id.

## [0.13.0] - 2026-10-09

### Added

- `slk later` now lists each saved message's files (`[File: name]`) and attachment images (`[Image: name]`), and prints an "N files not downloaded" hint like `slk messages`. Pass `--fetch-attachments` to download them to `~/.cache/slk/files/` and show the local paths. With `--json`, it also adds a `file_paths` map (file ID to local path).
- With `--fetch-attachments`, `slk later` draws downloaded images inline under their `[File:]` line in Ghostty, Kitty, iTerm2 and WezTerm, including inside tmux. This uses [chafa](https://hpjansson.org/chafa/) when it's installed. In other terminals, without chafa, or when output is piped, only the local path is shown. Pass `--no-image-preview` or set `SLK_IMAGE_PREVIEW=0` to download without drawing images.

## [0.12.1] - 2026-10-06

### Fixed

- `slk unread --json` now prints exactly one valid JSON document, with no workspace name lines mixed in. With one workspace (or `-w`), it prints `{"channels": [...], "dms": [...]}` alone. With several, it prints an object keyed by workspace name: `{"acme": {...}, "beta": {...}}`. This changes the output shape for multi-workspace callers.
- `slk unread -w WS` and `slk catchup -w WS` now limit themselves to that workspace. Before, they defaulted to all workspaces and ignored `-w`.
- `slk unread` text output shows workspace name headers only when it covers more than one workspace.

## [0.12.0] - 2026-09-30

### Added

- `slk thread subscribe <url>` follows a thread without posting in it, and `slk thread unsubscribe <url>` stops following it. The URL can point at the parent or any reply. Existing replies are marked read, so only new replies surface under Threads in `slk unread` and Slack's Threads view. `--json` reports the channel, thread, and last-read timestamps. Requires a session (`xoxc`) token; other token types get a hint instead of a bare API error.

## [0.11.2] - 2026-09-24

### Changed

- `slk deactivations` now breaks the active-account total into full members, multi-channel guests, and single-channel guests, excluding bots and deactivated accounts. The summary labels the total as Slack accounts rather than company members, and `--json` adds the same breakdown while retaining `active_members`. An older roster cache is re-fetched so the new counts cannot appear as zeros.

## [0.11.1] - 2026-09-23

### Fixed

- `slk sent` and URL-based message history now use built-in rational arithmetic for exact Slack timestamps instead of requiring the optional `bigdecimal` gem. A standalone install on Ruby 3.4+ works without development dependencies; CI checks the packaged gem in an isolated gem home.

## [0.11.0] - 2026-09-23

### Changed

- `slk sent` now expands your sent-message search hits into conversations: full paginated threads and DMs, merged channel windows (5 messages before and 30 minutes after your posts), and replies to your top-level posts. It groups by conversation and caps displayed messages with `--max` (default 200, `0` for all). `--before` and `--after-minutes` tune channel windows. `--mine` keeps the previous flat timeline and JSON shape.
- `slk sent --json` now returns `{date, range, conversations}`. Each conversation includes its workspace, channel, type, thread timestamp, `last_speaker_is_me`, `dropped_messages`, and chronological messages with sender, name, text, and `mine`. `channel_name` remains Slack's raw value; `channel_label` is the resolved display label for DMs and channels. The sender-only format remains available through `--mine --json`, with `channel_label` added to counts.

- `slk sent` text now wraps to the interactive terminal's width (or `--width N`), with indented reply and context continuations; `--no-wrap` disables wrapping. The redundant `▶` marker on your own messages and the last-speaker status lines are gone from text output; JSON still includes `last_speaker_is_me`. Thread headings now show the thread ID instead of repeating the parent message; channel and DM headings keep their readable names. A thin divider separates conversations without splitting context from new messages. Orphaned replies put their parent reference on a separate line so long thread IDs do not steal the message's wrap width.

### Added

- `slk sent --changed-since TIME` shows a stateless diff of conversations you participated in over `--lookback DAYS` (default 7). TIME accepts local `H:MM` or `HH:MM`, ISO datetime, Slack epoch/ts, or `90m`/`2h`/`1d`; clock times use the latest local occurrence (yesterday when that time has not arrived today). Search discovers conversations, but exact-timestamp history and replies determine what changed: old threads and DMs with new replies appear even when you did not post today. Channel chatter alone does not count; channel windows are fetched only for your own new top-level posts. Changed output orders conversations by latest activity, newest at the bottom, and includes up to `--context N` earlier messages (default 2). Text marks older context with `·` without a separate cutoff divider; JSON labels each new message. JSON adds `changed_since: {iso, ts}`, `lookback_days`, per-conversation `new_count` and `new_from_others`, and per-message `new`, retaining the flat, timestamp-sorted `thread_ts` contract. Thread subscriptions contribute unread followed threads when available. A paginated history scan per watched channel identifies active thread roots from Slack's `latest_reply` (rather than probing every root); quiet DMs use a one-message history probe. Edits/reactions do not change message timestamps; conversations you never posted in and very recent posts missing from Slack's search index remain blind spots.
- `slk sent [today|yesterday|YYYY-MM-DD]` finds conversations you posted in, across workspaces by default. `--since YYYY-MM-DD` searches through today, `-w` selects a workspace, and `--mine` shows only your indexed messages in a flat chronological timeline with per-channel counts. Slack's index can lag, excludes deleted messages, and uses your profile timezone for date operators; DM history bounds use your local timezone.

### Fixed

- `slk sent` now orders conversations with exact Slack timestamps and workspace/channel/thread tie-breakers, so identical start times stay deterministic across platforms.
- `slk sent --changed-since` no longer silently omits followed threads when their lookup fails due to network, rate-limit, authentication, or malformed-response errors. Unsupported or unauthorized-to-use subscription views still fall back to search-derived conversations. Sender lookup caches the authenticated user ID and reports a workspace-specific API error if Slack omits it. Deleted threads are recognized by Slack's error code, not message text, and invalid-time errors are limited to actual input conversions. Text wrapping falls back to 72 columns if a terminal cannot report its width.
- `slk sent` now includes the first post of each channel window in Slack history (and expands its replies), displays DM names even for threads, resolves group-DM participants, and shows file-only thread parents through file labels. Expanded replies now appear nested beneath their parent in text output, while JSON remains flat and timestamp-sorted with `thread_ts` links.
- Attachment and unfurl preview titles, authors, text, and image labels now decode HTML entities like message bodies.
- `slk search --all` now searches every workspace and tags each result. Search paginates past Slack's 100-result page size when `-n` requests more, and warns when the requested limit cuts off matches.

## [0.10.0] - 2026-09-18

### Added

- **`slk deactivations --tenure`** — how long each person stayed
  - Start dates come from the workspace's "Start Date" custom profile field, discovered from the team schema rather than hardcoded, since every workspace numbers its own fields. A date-typed field wins over a text one with the same label
  - `users.list` does not carry custom fields, so this costs one `users.profile.get` per person, and Slack rate-limits that endpoint to roughly eight calls a minute. The command says how long it will take before it starts, and only looks up the rows it is about to show
  - Every answer is cached the moment it arrives, not at the end, so interrupting a long lookup keeps the work already paid for. Accounts with no start date on file are cached too, otherwise every run would pay again to learn the same nothing
  - Tenure is counted in whole months: somebody who started on the 20th and left on the 3rd has not completed that month. An end date before the start is a data entry error rather than a negative tenure, and reads as blank
  - Blank means nobody filled the field in, and the column disappears entirely when no start date is known. `--tenure` with `--chart` is refused rather than ignored — a histogram has no row to hang a tenure on
- **`slk deactivations --csv`** — the spreadsheet that always gets asked for
  - Writes every match rather than the screenful `-n` would show: a truncated export is a wrong answer that looks like a right one
  - With `--tenure` it gains `started_on`, `tenure_months` and a readable `tenure` column; unknown start dates leave empty cells rather than zeros, so averaging tenure in a spreadsheet skips them instead of counting people who left the day they arrived
  - RFC 4180 quoting, hand-rolled, because Ruby 3.4 moved csv out of the default gems and this tool ships with no dependencies
  - Progress and warnings go to stderr, so `slk deactivations --csv > file.csv` captures only data

### Fixed

- **A cache that cannot be written no longer costs you the run.** `MetaCache.write` returns disk failures instead of raising them: a full or read-only disk means "no cache", not "no answer". This mattered most for start date lookups, which sit behind minutes of rate-limited calls, but it also fixed the deactivation roster scan, which crashed outright on an unwritable cache directory. Other exceptions still raise — a bug in the value being cached is not a disk problem
- **A cache that cannot be read no longer crashes.** An unreadable cache file now warns and is skipped, the same way a corrupt one already was. The file is left in place rather than deleted, since removing it needs the access that just failed
- **A malformed API response fails as an API error.** Slack replying with a JSON array, string or null instead of an object used to surface as `TypeError` or `NoMethodError` from whichever command happened to dig into it first
- **`slk cache clear` now clears all caches.** It removed only the user and channel caches while reporting "Cleared all caches"; start dates, deactivation rosters and resolved profiles survived it

## [0.9.0] - 2026-09-18

### Added

- **`slk deactivations`** — who left the workspace, and when
  - Slack has no "who left" endpoint. It does have `users.list`, which returns departed accounts with `deleted: true` and an `updated` epoch for the last change to the account — and for a deactivated account that change is almost always the deactivation itself. The help text says so out loud, because an admin who edits a departed profile afterwards moves the date forward, and a date that looks authoritative but is not should say which it is
  - Defaults to the 25 most recent departures, one per line with a full ISO date, so the output stays greppable. `-n 0` shows all of them
  - `slk deactivations 90d` (or `--since 90d`, `--since 2026-01-01`) narrows to a window; `--grep` filters across name, handle, title, email and user ID
  - `--chart` draws departures per calendar month across the whole window asked for, quiet months filled in with zero — a gap in a histogram should read as "nobody left", not as a month that never happened, and a quiet month at either end of the window still happened. Without `--since` it covers the last twelve months rather than the entire history of the workspace
  - An account Slack never dated cannot answer a question about a window, so it drops out of one — but the footer says how many did, rather than discarding them in silence
  - Bots and app users are excluded from the counts and the list; `--bots` puts them back
  - The roster is one API call per 1000 members, so the derived result is cached for six hours. The footer says how old it is, because "nobody left this week" and "nobody left since the last time you asked" are different statements. `--refresh` re-fetches

## [0.8.0] - 2026-08-30

### Added

- **`slk status` now answers the questions the status raises** — who can reach you, and whether the status is about to change on its own
  - Presence and DND appear as suffixes on the status line: `:computer: Working [away] [dnd until 3:00pm]`. Only exceptional states are labelled, so the workspace that differs stands out rather than being buried under "active" on every line
  - `[dnd until …]` covers a manual snooze and the configured DND hours alike — from the outside both mean messages do not notify — and reports the later end when both apply. `slk dnd` still breaks out which is which
  - Anything scheduled to turn on later is listed under the status, soonest first and without IDs; `slk status scheduled` remains the view to paste an ID from
  - Times carry a day when the end is not today, so an overnight window does not read as a time that has already passed
- **`slk status --json`** (and `slk status scheduled --json`) for scripts and statuslines
  - Always an array, one entry per workspace, even for a single workspace: a document whose shape changes with `-w` cannot be parsed by a script that did not pass it
  - `null` means "not checked" — skipped by a flag, or a lookup that failed — as distinct from checked-and-empty. A statusline that read a failed DND lookup as "DND off" would report the opposite of the truth
  - Every timestamp appears twice: Slack's own epoch under Slack's own field name, and an ISO 8601 string beside it
- **`--brief` and `--no-scheduled`** for the get view. It now costs up to four calls per workspace; `--no-scheduled` drops the internal `users.customStatus.list` lookup and `--brief` drops all three extras. `--quiet` skips them too, since their output would be discarded (`--json` still gathers them: it prints regardless)

### Changed

- A failed presence, DND or schedule lookup during `slk status` warns and omits that part instead of failing the command — the status itself is what was asked for. A rate limit stops the remaining extra lookups altogether rather than spending calls the status reads need

## [0.7.0] - 2026-08-03

### Added

- **`slk status schedule|scheduled|unschedule`** — queue statuses to turn on later
  - `slk status schedule "<text>" [:emoji:] <start-end>` schedules a status; emoji defaults to `:speech_balloon:`
  - Time windows accept bare 12- or 24-hour times (`1:30p-3:30p`, `13:30-15:30`) or an explicit `YYYY-MM-DD` date (`2026-08-04 9:00-17:00`)
  - Bare times resolve forward: a window at or before now rolls to tomorrow, and an end before the start crosses midnight (`11p-1a`)
  - A single am/pm carries across the range, so `1-3p` is 1pm to 3pm — unless that would invert it, leaving `9-5p` as 9am to 5pm
  - Ambiguous or impossible windows are rejected rather than guessed: `9-5` and `9a-5` (both read as crossing midnight and spanning 20 hours), `1p-1p`, a time DST skips, and unrecognized date forms such as `8/4` or `tomorrow`
  - The check applies only to a reading that had to be guessed, and only past 12 hours, so windows that say what they mean still work: `11p-1a`, `8p-9a`, `20:00-09:00`, `20:00-6`, and `9p-5`
  - `--start WHEN` / `--end WHEN` take `[YYYY-MM-DD ]TIME` each, for windows the single-date range cannot express: `--start "2026-08-12 8a" --end "2026-08-14 5p"`. Omitting `--end` schedules a status with no expiry
  - `--with-dnd` also pauses notifications while the status is active
  - `slk status scheduled` lists pending statuses with their IDs across every workspace; `slk status unschedule <id>` looks up which workspace owns the ID rather than assuming the primary one (`-w`/`--all` still override)
  - `slk status scheduled` marks the one Slack reports as currently applied with `[active]`
  - Backed by Slack's internal `users.customStatus.*` endpoints, which require form-encoded bodies and only return the scheduled section when `statuses_count_per_section` is sent. Responses are checked rather than trusted: an absent `scheduled_statuses` section, a create that echoes nothing back, a status payload with no id, and a delete the following list still shows all raise instead of reporting success

### Changed

- New `Slk::UsageError` (bad invocation) and `Slk::TimeFormatError` (unparseable time) error types. `slk` prints them without an error-type label, and callers can rescue malformed input without also swallowing arity or range errors from their own code
- Flags that take a value now reject a missing one or a following flag instead of shifting `nil`. This covers `--start`, `--end`, `-p` and `-d` on `status`, and `-w`/`--workspace` everywhere — a trailing `slk status -w` previously applied to *every* workspace and exited 0

### Fixed

- `slk status unschedule` no longer reports a successful cancel as a failure when the confirming re-read fails (a network error, a rate limit, or Slack dropping the `scheduled_statuses` section — which is exactly what happens when you cancel your only scheduled status). The cancel is reported with an explicit "could not confirm" caveat and exit 0; only a status still demonstrably present is an error
- `slk status schedule` again reports an unusable Slack response as "check the status picker to see whether it was created" rather than the less actionable "returned a scheduled status with no id"
- `Slk::UsageError` no longer files a backtrace in `~/.cache/slk/error.log`; a mistyped flag is not a fault to investigate later
- SSH key validation no longer hangs on Windows when the private key is passphrase-protected. `ssh-keygen` prompts on the console rather than on stdin, so the prompt could not be answered or dismissed; it is now given an empty passphrase up front and reports the unsupported key instead of waiting

## [0.6.0] - 2026-04-27

### Added

- **`slk who [target]`** — compact teems-style profile card for self or any user
  - Targets: positional arg accepts `Uxxx`, display name, real name, or email; defaults to self
  - `--full` expands into Contact / People / About me sections matching the Slack web profile
  - `--json` emits the full Profile struct for piping
  - `--refresh` bypasses both the per-run memo and the on-disk meta cache
  - `--all` prints every match in turn; `--pick N` picks the Nth match non-interactively
  - Multi-match disambiguation: prints a numbered list on stderr and prompts on a TTY; non-TTY contexts raise instead of silently picking
  - Renders Slack Connect external users with a stripped layout (`external — <home workspace>`)
  - Marks deactivated accounts with a bold `deactivated account` tag (and `deactivated: true` in JSON)
  - Type-aware custom field rendering: `link` fields use OSC 8 hyperlinks with their `alt` label, `date` fields show "Jun 17, 2024 (1y 10mo ago)", `user` fields resolve one level (name + pronouns + title)
- **`slk org [target]`** — walks the supervisor chain upward from the target
  - `--depth N` caps traversal (default 5); cycle-safe via seen-set
  - Indented tree with `└─ ├─ │` glyphs; `← you` marker on whichever node is the authenticated user
- New `Api::Team` wrapper for `team.info` and `team.profile.get`, plus `Api::Users#profile_for(user_id, include_labels:)`
- `Services::ProfileResolver`, `ProfileBuilder`, `UserMatcher`, `UserPicker`, `WhoTargetResolver`, `MetaCache` services backing the new commands
- Hidden `slk debug profile <uid>` subcommand for inspecting raw profile/info/schema responses

### Changed

- `ApiError` now carries a typed `code` symbol (`:user_not_found`, `:ratelimited`, `:network_error`, `:unauthorized`, `:http_error`, `:invalid_json`, `:missing_scope`); `ApiClient` populates it on every raise
- `ProfileResolver` only swallows `:user_not_found` from `users.profile.get` (Slack Connect fallback to `users.info`); other API errors propagate so callers can surface them
- CI matrix now uses `bundler-cache` and runs `bundle exec rake test`; new `coverage` job enforces a 95/95 line/branch SimpleCov threshold
- Pinned `parallel < 2.0` in dev/test bundle to keep Ruby 3.2 compatible with current rubocop

### Fixed

- `slk org` no longer mislabels the wrong node with `← you` when invoked against a teammate — the marker now compares each node against the authenticated user id

## [0.5.0] - 2026-04-13

### Added

- **`--fetch-attachments` flag** - Download message files and attachment images to local cache
  - Downloads Slack files (authed) and public attachment images (Giphy, Tenor, etc.)
  - Cached to `~/.cache/slk/files/{workspace}/` with skip-on-rerun
  - Shows copyable local file paths in output: `[File: /path/to/file.png]`
  - Works with `messages`, `thread`, and `--threads` inline replies
  - Summary line when files are present: `9 files not downloaded. Use --fetch-attachments to download.`
  - Follows up to 3 redirect hops with relative URL resolution

### Changed

- Added `rubocop` as a dev dependency for linting

### Fixed

- **`thread` command** - Extracted `resolve_and_display_thread` to fix rubocop complexity warnings

## [0.4.2] - 2026-03-01

### Added

- **Ghostty/Kitty terminal support** - Inline emoji images now work in Ghostty and Kitty terminals
  - Uses Kitty graphics protocol with Unicode placeholders for proper tmux support
  - Images clear correctly with `clear` command (no floating artifacts)
  - Converts GIF/JPEG to PNG automatically (macOS only via `sips`)

- **`later` command** - View Slack's "Save for Later" items
  - Lists saved messages with content preview
  - Filter by state: `--completed`, `--in-progress`
  - `--counts` for summary statistics (total, overdue, with due dates)
  - `--no-content` to skip fetching message text
  - `--workspace-emoji` for inline custom emoji images
  - `--width N` to wrap text at N columns
  - `--no-wrap` to truncate messages to single line
  - `--json` output includes message content

### Changed

- New `TextProcessor` service centralizes text processing (HTML decode, mentions, emoji)
- New `MessageResolver` service extracted from activity command for reuse
- Refactored formatters to use shared TextProcessor

### Fixed

- **`thread` command** - Fixed fetching wrong message when using `slk thread <url>`
  - Now uses `conversations.replies` directly instead of `conversations.history` with limit 1
  - Previously could return the wrong message if newer messages existed in the channel
  - Tightened URL validation to reject non-message URLs (e.g. channel-only URLs) early

## [0.4.0] - 2026-01-30

### Added

- **Windows Support** - slk now runs on Windows
  - Uses `%APPDATA%` and `%LOCALAPPDATA%` for config/cache directories
  - Cross-platform command detection with `Open3.capture3`
  - Proper NTFS permission handling (skips `chmod` on Windows)
  - New `Support::Platform` module for OS-specific behavior
  - CI testing on Windows (Ruby 3.2, 3.3, 3.4, 4.0)

### Changed

- New `UserLookup` service consolidates duplicate user name resolution logic
- Removed ~65 lines of duplicated code from `MentionReplacer` and `MessageFormatter`

## [0.3.0] - 2026-01-16

### Added

- `-vv`/`--very-verbose` flag for detailed API debugging with timing and response bodies
- SSH key validation and token migration when keys change
- Public key validation (ensures it matches private key)
- `config unset` command for removing configuration values
- CI infrastructure with GitHub Actions (Ruby 3.2-4.0, macOS, Ubuntu)

### Changed

- Improved error handling throughout with comprehensive tests
- Better SSH key error messages with public key prompting
- Cache user lookups to reduce API calls
- Improved rate limit error messages

### Fixed

- Test output no longer leaks to stdout
- All rubocop offenses resolved

## [0.2.0] - 2025-01-15

### Added

- `--workspace-emoji` flag for messages command to display custom workspace emoji as inline images (experimental, requires iTerm2/WezTerm/Mintty)
- JSON output now includes resolved user and channel names for `messages`, `activity`, and `unread` commands

### Changed

- Config/cache directories renamed from `slack-cli` to `slk`
- Repository renamed from `slack-cli` to `slk`

### Fixed

- `error()` helper now returns exit code 1 for proper shell exit status

## [0.1.0] - 2025-01-14

Initial release of the Ruby rewrite. Pure Ruby, no external dependencies.

### Added

- **Commands**
  - `status` - Get or set your Slack status with emoji and duration
  - `presence` - Toggle between active/away presence
  - `dnd` - Manage Do Not Disturb (enable, disable, with duration)
  - `messages` - Read channel or DM messages with reactions and threads
  - `thread` - View message threads directly from URL
  - `unread` - View and clear unread messages across workspaces
  - `catchup` - Quick summary of mentions and DMs
  - `activity` - View recent workspace activity (mentions, reactions, threads)
  - `preset` - Define and apply status presets (status + presence + DND)
  - `workspaces` - Manage multiple Slack workspaces
  - `cache` - Manage user/channel name cache
  - `emoji` - Download and search workspace custom emoji
  - `config` - Interactive setup and configuration

- **Features**
  - Multi-workspace support with easy switching (`-w` flag or `--all`)
  - Encrypted token storage using `age` with SSH keys
  - XDG-compliant configuration directories
  - HTTP connection reuse for better performance
  - Inline emoji images in supported terminals (iTerm2, tmux)
  - Reaction timestamps showing when users reacted
  - Block Kit message rendering
  - User and channel mention resolution
  - Verbose mode (`-v`) for API call debugging
  - JSON output mode (`--json`) for scripting

- **Developer Experience**
  - 542 tests with 1082 assertions
  - Pure Ruby stdlib - no gem dependencies
  - Ruby 3.2+ with modern features (Data.define, pattern matching)

[Unreleased]: https://github.com/ericboehs/slk/compare/v0.18.0...HEAD
[0.18.0]: https://github.com/ericboehs/slk/compare/v0.17.0...v0.18.0
[0.17.0]: https://github.com/ericboehs/slk/releases/tag/v0.17.0
[0.16.0]: https://github.com/ericboehs/slk/releases/tag/v0.16.0
[0.15.0]: https://github.com/ericboehs/slk/releases/tag/v0.15.0
[0.14.0]: https://github.com/ericboehs/slk/releases/tag/v0.14.0
[0.13.0]: https://github.com/ericboehs/slk/releases/tag/v0.13.0
[0.12.1]: https://github.com/ericboehs/slk/releases/tag/v0.12.1
[0.12.0]: https://github.com/ericboehs/slk/releases/tag/v0.12.0
[0.11.2]: https://github.com/ericboehs/slk/releases/tag/v0.11.2
[0.11.1]: https://github.com/ericboehs/slk/releases/tag/v0.11.1
[0.11.0]: https://github.com/ericboehs/slk/releases/tag/v0.11.0
[0.10.0]: https://github.com/ericboehs/slk/releases/tag/v0.10.0
[0.9.0]: https://github.com/ericboehs/slk/releases/tag/v0.9.0
[0.8.0]: https://github.com/ericboehs/slk/releases/tag/v0.8.0
[0.7.0]: https://github.com/ericboehs/slk/releases/tag/v0.7.0
[0.6.0]: https://github.com/ericboehs/slk/releases/tag/v0.6.0
[0.5.0]: https://github.com/ericboehs/slk/releases/tag/v0.5.0
[0.4.2]: https://github.com/ericboehs/slk/releases/tag/v0.4.2
[0.4.0]: https://github.com/ericboehs/slk/releases/tag/v0.4.0
[0.3.0]: https://github.com/ericboehs/slk/releases/tag/v0.3.0
[0.2.0]: https://github.com/ericboehs/slk/releases/tag/v0.2.0
[0.1.0]: https://github.com/ericboehs/slk/releases/tag/v0.1.0
