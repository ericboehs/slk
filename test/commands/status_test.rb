# frozen_string_literal: true

require 'test_helper'

class StatusCommandTest < Minitest::Test
  def setup
    @mock_client = MockApiClient.new
    @io = StringIO.new
    @err = StringIO.new
    @output = Slk::Formatters::Output.new(io: @io, err: @err, color: false)
  end

  def create_runner(workspaces: nil)
    # Create a mock token store
    token_store = Object.new
    workspace_list = workspaces || [mock_workspace('test')]

    token_store.define_singleton_method(:workspace) do |name|
      workspace_list.find { |w| w.name == name } || workspace_list.first
    end

    token_store.define_singleton_method(:all_workspaces) { workspace_list }
    token_store.define_singleton_method(:workspace_names) { workspace_list.map(&:name) }
    token_store.define_singleton_method(:empty?) { workspace_list.empty? }
    token_store.define_singleton_method(:on_warning=) { |_| nil }

    config = Object.new
    config.define_singleton_method(:primary_workspace) { workspace_list.first&.name }
    config.define_singleton_method(:emoji_dir) { nil }
    config.define_singleton_method(:on_warning=) { |_| nil }
    config.define_singleton_method(:[]) { |_| nil }

    preset_store = Object.new
    preset_store.define_singleton_method(:on_warning=) { |_| nil }

    Slk::Runner.new(
      output: @output,
      config: config,
      token_store: token_store,
      api_client: @mock_client,
      preset_store: preset_store
    )
  end

  def test_get_status_displays_status
    @mock_client.stub('users.profile.get', {
                        'ok' => true,
                        'profile' => {
                          'status_text' => 'Working',
                          'status_emoji' => ':computer:',
                          'status_expiration' => 0
                        }
                      })

    runner = create_runner
    command = Slk::Commands::Status.new([], runner: runner)
    result = command.execute

    assert_equal 0, result
    assert_includes @io.string, 'Working'
    assert_includes @io.string, ':computer:'
  end

  def test_get_status_shows_no_status_message
    @mock_client.stub('users.profile.get', {
                        'ok' => true,
                        'profile' => {
                          'status_text' => '',
                          'status_emoji' => '',
                          'status_expiration' => 0
                        }
                      })

    runner = create_runner
    command = Slk::Commands::Status.new([], runner: runner)
    result = command.execute

    assert_equal 0, result
    assert_includes @io.string, '(no status set)'
  end

  def test_set_status_calls_api
    @mock_client.stub('users.profile.set', { 'ok' => true })

    runner = create_runner
    command = Slk::Commands::Status.new(['Working from home', ':house:'], runner: runner)
    result = command.execute

    assert_equal 0, result

    call = @mock_client.calls.find { |c| c[:method] == 'users.profile.set' }
    assert call, 'Expected users.profile.set to be called'
    assert_equal 'Working from home', call[:params][:profile][:status_text]
    assert_equal ':house:', call[:params][:profile][:status_emoji]
  end

  def test_set_status_with_duration
    @mock_client.stub('users.profile.set', { 'ok' => true })

    runner = create_runner
    command = Slk::Commands::Status.new(['Meeting', ':calendar:', '1h'], runner: runner)
    result = command.execute

    assert_equal 0, result

    call = @mock_client.calls.find { |c| c[:method] == 'users.profile.set' }
    assert call
    # Should have expiration set
    assert call[:params][:profile][:status_expiration].positive?
  end

  def test_clear_status
    @mock_client.stub('users.profile.set', { 'ok' => true })

    runner = create_runner
    command = Slk::Commands::Status.new(['clear'], runner: runner)
    result = command.execute

    assert_equal 0, result

    call = @mock_client.calls.find { |c| c[:method] == 'users.profile.set' }
    assert call
    assert_equal '', call[:params][:profile][:status_text]
    assert_equal '', call[:params][:profile][:status_emoji]
  end

  def test_help_option
    runner = create_runner
    command = Slk::Commands::Status.new(['--help'], runner: runner)
    result = command.execute

    assert_equal 0, result
    assert_includes @io.string, 'slk status'
    assert_includes @io.string, 'OPTIONS'
  end

  def test_api_error_returns_one
    # Make the API raise an error by redefining get
    api_client = Object.new
    api_client.define_singleton_method(:get) do |_workspace, _method, _params = {}|
      raise Slk::ApiError, 'channel_not_found'
    end
    api_client.define_singleton_method(:post) do |_workspace, _method, _params = {}|
      raise Slk::ApiError, 'channel_not_found'
    end

    runner = create_runner
    # Replace the api_client
    runner.instance_variable_set(:@api_client, api_client)

    command = Slk::Commands::Status.new([], runner: runner)
    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'Failed'
  end

  def test_set_status_with_presence_option
    @mock_client.stub('users.profile.set', { 'ok' => true })
    @mock_client.stub('users.setPresence', { 'ok' => true })

    runner = create_runner
    command = Slk::Commands::Status.new(['Working', ':computer:', '-p', 'away'], runner: runner)
    result = command.execute

    assert_equal 0, result

    presence_call = @mock_client.calls.find { |c| c[:method] == 'users.setPresence' }
    assert presence_call
    assert_equal 'away', presence_call[:params][:presence]
  end

  def test_set_status_with_dnd_option
    @mock_client.stub('users.profile.set', { 'ok' => true })
    @mock_client.stub('dnd.setSnooze', { 'ok' => true, 'snooze_enabled' => true })

    runner = create_runner
    command = Slk::Commands::Status.new(['Focus', ':headphones:', '-d', '2h'], runner: runner)
    result = command.execute

    assert_equal 0, result

    dnd_call = @mock_client.calls.find { |c| c[:method] == 'dnd.setSnooze' }
    assert dnd_call
    assert_equal 120, dnd_call[:params][:num_minutes]
  end

  def test_set_status_with_dnd_off
    @mock_client.stub('users.profile.set', { 'ok' => true })
    @mock_client.stub('dnd.endSnooze', { 'ok' => true })

    runner = create_runner
    command = Slk::Commands::Status.new(['Working', ':computer:', '-d', 'off'], runner: runner)
    result = command.execute

    assert_equal 0, result

    dnd_call = @mock_client.calls.find { |c| c[:method] == 'dnd.endSnooze' }
    assert dnd_call
  end

  def test_unknown_option_returns_error
    runner = create_runner
    command = Slk::Commands::Status.new(['--invalid-option'], runner: runner)
    result = command.execute

    assert_equal 1, result
    assert_includes @err.string, 'Unknown option'
    assert_includes @err.string, '--invalid-option'
  end

  def test_known_options_are_accepted
    @mock_client.stub('users.profile.set', { 'ok' => true })
    @mock_client.stub('users.setPresence', { 'ok' => true })

    runner = create_runner
    # Test valid options -p and -d
    command = Slk::Commands::Status.new(['Working', '-p', 'away'], runner: runner)
    result = command.execute

    assert_equal 0, result
    refute_includes @err.string, 'Unknown option'
  end

  def test_set_status_default_emoji_when_none_provided
    @mock_client.stub('users.profile.set', { 'ok' => true })
    runner = create_runner
    Slk::Commands::Status.new(['Lunch'], runner: runner).execute
    call = @mock_client.calls.find { |c| c[:method] == 'users.profile.set' }
    assert_equal ':speech_balloon:', call[:params][:profile][:status_emoji]
  end

  def test_get_status_with_explicit_workspace_option
    @mock_client.stub('users.profile.get', { 'ok' => true,
                                             'profile' => { 'status_text' => '', 'status_emoji' => '' } })
    runner = create_runner(workspaces: [mock_workspace('one'), mock_workspace('two')])
    Slk::Commands::Status.new(['-w', 'one'], runner: runner).execute
    refute_includes @io.string, 'two'
  end

  def test_get_status_multi_workspace_shows_workspace_label
    @mock_client.stub('users.profile.get', { 'ok' => true,
                                             'profile' => { 'status_text' => 'Hi',
                                                            'status_emoji' => ':wave:' } })
    runner = create_runner(workspaces: [mock_workspace('one'), mock_workspace('two')])
    Slk::Commands::Status.new([], runner: runner).execute
    assert_includes @io.string, 'one'
    assert_includes @io.string, 'two'
  end

  def test_set_status_presence_active_translates_to_auto
    @mock_client.stub('users.profile.set', { 'ok' => true })
    @mock_client.stub('users.setPresence', { 'ok' => true })
    runner = create_runner
    Slk::Commands::Status.new(['Working', '-p', 'active'], runner: runner).execute
    presence_call = @mock_client.calls.find { |c| c[:method] == 'users.setPresence' }
    assert_equal 'auto', presence_call[:params][:presence]
  end

  def test_show_all_workspaces_hint_with_multiple
    @mock_client.stub('users.profile.set', { 'ok' => true })
    runner = create_runner(workspaces: [mock_workspace('a'), mock_workspace('b')])
    Slk::Commands::Status.new(['Hello'], runner: runner).execute
    assert_match(/--all/, @io.string)
  end

  def test_show_all_workspaces_hint_skipped_with_workspace
    @mock_client.stub('users.profile.set', { 'ok' => true })
    runner = create_runner(workspaces: [mock_workspace('a'), mock_workspace('b')])
    Slk::Commands::Status.new(['Hello', '-w', 'a'], runner: runner).execute
    refute_match(/Tip/, @io.string)
  end

  def test_clear_with_workspace_filter
    @mock_client.stub('users.profile.set', { 'ok' => true })
    runner = create_runner(workspaces: [mock_workspace('a'), mock_workspace('b')])
    Slk::Commands::Status.new(['clear', '-w', 'a'], runner: runner).execute
    # Successfully cleared
    assert_includes @io.string, 'cleared'
  end

  def test_display_status_with_inline_image_when_supported
    Dir.mktmpdir do |dir|
      emoji_dir = File.join(dir, 'test')
      FileUtils.mkdir_p(emoji_dir)
      File.binwrite(File.join(emoji_dir, 'computer.png'), "\x89PNG\r\n\n#{'a' * 80}")

      @mock_client.stub('users.profile.get', {
                          'ok' => true,
                          'profile' => {
                            'status_text' => 'Coding', 'status_emoji' => ':computer:',
                            'status_expiration' => Time.now.to_i + 3600
                          }
                        })
      runner = create_runner
      runner.config.define_singleton_method(:emoji_dir) { dir }
      command = Slk::Commands::Status.new([], runner: runner)
      command.stub(:inline_images_supported?, true) do
        command.stub(:print_inline_image_with_text, ->(_p, _t, **_o) { true }) do
          command.execute
        end
      end
    end
  end

  def test_find_workspace_emoji_returns_nil_for_empty_emoji
    runner = create_runner
    command = Slk::Commands::Status.new([], runner: runner)
    assert_nil command.send(:find_workspace_emoji, 'test', '')
  end

  def test_find_workspace_emoji_returns_nil_when_dir_missing
    runner = create_runner
    command = Slk::Commands::Status.new([], runner: runner)
    runner.config.define_singleton_method(:emoji_dir) { '/no/such/path' }
    assert_nil command.send(:find_workspace_emoji, 'test', 'foo')
  end

  def test_print_status_with_image_text_only
    runner = create_runner
    command = Slk::Commands::Status.new([], runner: runner)
    captured = []
    command.stub(:print_inline_image_with_text, ->(_p, t, **_o) { captured << t }) do
      status = Slk::Models::Status.new(text: '', emoji: ':a:', expiration: 0)
      command.send(:print_status_with_image, '/tmp/img.png', status)
    end
    refute_includes captured.first, '('
  end

  def test_print_status_with_image_text_and_remaining
    runner = create_runner
    command = Slk::Commands::Status.new([], runner: runner)
    captured = []
    command.stub(:print_inline_image_with_text, ->(_p, t, **_o) { captured << t }) do
      status = Slk::Models::Status.new(text: 'Working', emoji: ':a:', expiration: Time.now.to_i + 3600)
      command.send(:print_status_with_image, '/tmp/img.png', status)
    end
    assert_match(/Working/, captured.first)
    assert_match(/\(/, captured.first)
  end

  # --- scheduling -----------------------------------------------------------

  def scheduled_payload(overrides = {})
    {
      'id' => 'CS0123ABCDEF',
      'text' => 'Dentist Appt',
      'emoji' => ':paw_prints:',
      'is_dnd' => false,
      'is_active' => false,
      'date_scheduled' => Time.new(2026, 8, 3, 13, 30, 0).to_i,
      'date_expire' => Time.new(2026, 8, 3, 15, 30, 0).to_i
    }.merge(overrides)
  end

  def stub_schedule
    @mock_client.stub('users.customStatus.schedule',
                      { 'ok' => true, 'scheduled_status' => scheduled_payload })
  end

  def run_status(args, runner: nil)
    command = Slk::Commands::Status.new(args, runner: runner || create_runner)
    [command.execute, @mock_client.calls.last]
  end

  # Simulates one workspace rejecting the call while the others succeed.
  def fail_on_workspace(name, message = 'too_many_scheduled_statuses')
    original = @mock_client.method(:post_form)
    @mock_client.define_singleton_method(:post_form) do |workspace, method, params = {}|
      raise Slk::ApiError, message if workspace.name == name

      original.call(workspace, method, params)
    end
  end

  def three_workspaces
    create_runner(workspaces: [mock_workspace('alpha'), mock_workspace('beta'), mock_workspace('gamma')])
  end

  # A stateful stand-in for the list/delete endpoint pair: deleting an id
  # removes it, so the confirming re-read in Api::CustomStatus sees it gone.
  # A flat stub would report every id as still scheduled after its own delete.
  def stub_scheduled_store(ids_by_workspace)
    store = Hash.new { |hash, key| hash[key] = [] }
    ids_by_workspace.each { |name, ids| store[name] = ids.map { |id| scheduled_payload('id' => id) } }

    @mock_client.define_singleton_method(:post_form) do |workspace, method, params = {}|
      @calls << { workspace: workspace.name, method: method, params: params }
      case method
      when 'users.customStatus.list' then { 'ok' => true, 'scheduled_statuses' => store[workspace.name] }
      when 'users.customStatus.deleteScheduled'
        store.each_value { |list| list.reject! { |status| status['id'] == params[:custom_status_id] } }
        { 'ok' => true }
      else { 'ok' => true }
      end
    end
  end

  def calls_to(method) = @mock_client.calls.select { |call| call[:method] == method }

  def deleted_ids = calls_to('users.customStatus.deleteScheduled').map { |call| call[:params][:custom_status_id] }

  def listed_workspaces = calls_to('users.customStatus.list').map { |call| call[:workspace] }

  def test_schedule_sends_parsed_window_to_the_api
    stub_schedule
    future = Time.now + (24 * 3600)
    date = future.strftime('%Y-%m-%d')

    result, call = run_status(['schedule', 'Dentist Appt', ':paw_prints:', "#{date} 13:30-15:30"])

    assert_equal 0, result
    assert_equal 'users.customStatus.schedule', call[:method]
    assert_equal 'Dentist Appt', call[:params][:text]
    assert_equal ':paw_prints:', call[:params][:emoji]
    assert_equal Time.new(future.year, future.month, future.day, 13, 30, 0).to_i.to_s,
                 call[:params][:date_scheduled]
    assert_equal Time.new(future.year, future.month, future.day, 15, 30, 0).to_i.to_s,
                 call[:params][:date_expire]
  end

  def test_schedule_accepts_a_bare_time_range
    stub_schedule

    result, call = run_status(['schedule', 'Dentist Appt', ':paw_prints:', '1:30p-3:30p'])

    assert_equal 0, result
    assert_equal 'users.customStatus.schedule', call[:method]
  end

  def test_schedule_defaults_the_emoji
    stub_schedule

    _result, call = run_status(['schedule', 'Dentist Appt', '1:30p-3:30p'])

    assert_equal ':speech_balloon:', call[:params][:emoji]
  end

  def test_schedule_passes_dnd_flag
    stub_schedule

    _result, call = run_status(['schedule', 'Heads down', ':no_bell:', '1:30p-3:30p', '--with-dnd'])

    assert_equal 'true', call[:params][:is_dnd]
  end

  def test_schedule_reports_the_created_status
    stub_schedule

    run_status(['schedule', 'Dentist Appt', ':paw_prints:', '1:30p-3:30p'])

    assert_includes @io.string + @err.string, 'Dentist Appt'
  end

  def test_schedule_without_text_errors
    result, = run_status(['schedule'])

    assert_equal 1, result
    assert_includes @err.string, 'Usage: slk status schedule'
  end

  def test_schedule_without_a_time_range_errors
    result, = run_status(['schedule', 'Dentist Appt', ':paw_prints:'])

    assert_equal 1, result
    assert_includes @err.string, 'Missing time range'
  end

  # Not shaped like a range at all, so it never reaches the parser. The message
  # must still name what was rejected rather than claim the range was omitted.
  def test_schedule_with_an_unparseable_range_errors
    result, = run_status(['schedule', 'Dentist Appt', ':paw_prints:', '99:99-100:00'])

    assert_equal 1, result
    assert_includes @err.string, 'Unrecognized argument: 99:99-100:00'
  end

  # Only YYYY-MM-DD parses. Accepting the range and dropping the date silently
  # scheduled the status for today instead.
  def test_schedule_rejects_an_unsupported_date_prefix
    result, = run_status(['schedule', 'OOO', ':palm_tree:', '8/4', '9:00-17:00'])

    assert_equal 1, result
    assert_includes @err.string, 'Unrecognized argument: 8/4 9:00-17:00'
    assert_empty @mock_client.calls
  end

  def test_schedule_rejects_trailing_junk_after_a_valid_range
    result, = run_status(['schedule', 'Dentist Appt', ':paw_prints:', '1:30p-3:30p', 'GARBAGE'])

    assert_equal 1, result
    assert_includes @err.string, 'Unrecognized argument'
    assert_empty @mock_client.calls
  end

  # Range-shaped but out of range, so the parser raises and the command reports it.
  def test_schedule_with_an_invalid_hour_reports_the_parser_error
    result, = run_status(['schedule', 'Dentist Appt', ':paw_prints:', '25:00-26:00'])

    assert_equal 1, result
    assert_includes @err.string, 'Invalid hour'
  end

  # The positional range shares one date between both times, so a multi-day
  # window is only reachable through the flags.
  def test_schedule_with_start_and_end_flags_spans_multiple_days
    stub_schedule

    result, call = run_status(['schedule', 'OOO', ':palm_tree:',
                               '--start', '2026-08-12 8a', '--end', '2026-08-14 17:00'])

    assert_equal 0, result
    assert_equal Time.new(2026, 8, 12, 8, 0, 0).to_i.to_s, call[:params][:date_scheduled]
    assert_equal Time.new(2026, 8, 14, 17, 0, 0).to_i.to_s, call[:params][:date_expire]
  end

  # ScheduledStatus and the API already model an absent expiry; the positional
  # range just had no way to ask for it.
  def test_schedule_without_end_flag_omits_the_expiry
    stub_schedule

    result, call = run_status(['schedule', 'Heads down', ':no_bell:', '--start', '2026-08-12 8a'])

    assert_equal 0, result
    assert_equal Time.new(2026, 8, 12, 8, 0, 0).to_i.to_s, call[:params][:date_scheduled]
    refute call[:params].key?(:date_expire)
  end

  def test_schedule_rejects_end_flag_without_start
    result, = run_status(['schedule', 'OOO', ':palm_tree:', '--end', '2026-08-14 17:00'])

    assert_equal 1, result
    assert_includes @err.string, '--end requires --start'
    assert_empty @mock_client.calls
  end

  def test_schedule_rejects_mixing_a_range_with_the_flags
    result, = run_status(['schedule', 'OOO', ':palm_tree:', '1:30p-3:30p', '--start', '2026-08-12 8a'])

    assert_equal 1, result
    assert_includes @err.string, 'not both'
    assert_empty @mock_client.calls
  end

  # An explicit end is unambiguous, so a backwards window is an error rather
  # than something to roll forward a day.
  def test_schedule_rejects_end_before_start
    result, = run_status(['schedule', 'OOO', ':palm_tree:',
                          '--start', '2026-08-14 17:00', '--end', '2026-08-12 8a'])

    assert_equal 1, result
    assert_includes @err.string, 'is not after --start'
    assert_empty @mock_client.calls
  end

  def test_schedule_reports_an_unparseable_start_flag
    result, = run_status(['schedule', 'OOO', ':palm_tree:', '--start', 'next tuesday'])

    assert_equal 1, result
    assert_includes @err.string, 'Invalid time: next tuesday'
    assert_empty @mock_client.calls
  end

  # Aborting the loop would leave the user re-running to fix the tail, which
  # double-schedules every workspace that already succeeded.
  def test_schedule_continues_past_a_failing_workspace
    stub_schedule
    runner = three_workspaces
    fail_on_workspace('beta')

    result, = run_status(['schedule', 'Dentist Appt', ':paw_prints:', '1:30p-3:30p', '--all'], runner: runner)

    assert_equal 1, result
    assert_includes @io.string, 'Scheduled on alpha'
    assert_includes @io.string, 'Scheduled on gamma'
    assert_includes @err.string, 'beta: too_many_scheduled_statuses'
  end

  # `scheduled` lists every workspace, so an ID pasted back in may belong to a
  # non-primary one. Defaulting to primary failed with a bare Slack error.
  # The id lives on beta specifically: on alpha, taking the first workspace
  # would pass without looking anything up.
  def test_unschedule_finds_the_workspace_owning_the_id
    runner = three_workspaces
    stub_scheduled_store('beta' => %w[CS0123ABCDEF])

    result, = run_status(%w[unschedule CS0123ABCDEF], runner: runner)

    assert_equal 0, result
    assert_equal(%w[beta], calls_to('users.customStatus.deleteScheduled').map { |call| call[:workspace] })
    assert_includes @io.string, 'Cancelled scheduled status on beta'
  end

  def test_unschedule_reports_an_id_no_workspace_owns
    runner = three_workspaces
    stub_scheduled_store({})

    result, = run_status(%w[unschedule CSNOSUCHID], runner: runner)

    assert_equal 1, result
    assert_includes @err.string, 'No scheduled status CSNOSUCHID found'
    assert_empty deleted_ids
  end

  # An explicit -w must not pay for the lookup or be overridden by it.
  def test_unschedule_with_workspace_flag_skips_the_owner_lookup
    runner = three_workspaces
    stub_scheduled_store('gamma' => %w[CS0123ABCDEF])

    result, = run_status(['unschedule', 'CS0123ABCDEF', '-w', 'gamma'], runner: runner)

    assert_equal 0, result
    assert_equal %w[CS0123ABCDEF], deleted_ids
    # gamma is still listed once, by the post-delete confirmation.
    assert_equal %w[gamma], listed_workspaces.uniq
  end

  # A failed lookup must not masquerade as "not found".
  def test_unschedule_warns_when_a_workspace_cannot_be_checked
    runner = three_workspaces
    stub_scheduled_store('beta' => %w[CS0123ABCDEF])
    fail_on_workspace('alpha', 'service_unavailable')

    result, = run_status(%w[unschedule CS0123ABCDEF], runner: runner)

    assert_equal 0, result
    assert_includes @err.string, 'Could not check alpha: service_unavailable'
    assert_includes @io.string, 'Cancelled scheduled status on beta'
  end

  # Saying "not found" flatly would contradict the warning printed a line above.
  def test_unschedule_qualifies_not_found_when_a_workspace_was_unreachable
    runner = three_workspaces
    stub_scheduled_store({})
    fail_on_workspace('alpha', 'service_unavailable')

    result, = run_status(%w[unschedule CS0123ABCDEF], runner: runner)

    assert_equal 1, result
    assert_includes @err.string, 'CS0123ABCDEF was not found, but alpha could not be checked'
    assert_includes @err.string, '-w'
    assert_empty deleted_ids
  end

  # Checking the rest would spend more calls against the same limit and still
  # not answer the question.
  def test_unschedule_stops_on_a_rate_limit_rather_than_checking_the_rest
    runner = three_workspaces
    stub_scheduled_store('beta' => %w[CS0123ABCDEF])
    original = @mock_client.method(:post_form)
    @mock_client.define_singleton_method(:post_form) do |workspace, method, params = {}|
      if workspace.name == 'alpha'
        # Recorded before raising, so the test can see the check was attempted.
        @calls << { workspace: workspace.name, method: method, params: params }
        raise Slk::RateLimitError.new('ratelimited', retry_after: 30)
      end

      original.call(workspace, method, params)
    end

    result, = run_status(%w[unschedule CS0123ABCDEF], runner: runner)

    assert_equal 1, result
    assert_includes @err.string, 'ratelimited'
    # alpha was checked; beta and gamma never were.
    assert_equal %w[alpha], listed_workspaces
    assert_empty deleted_ids
  end

  # Slack's delete reports ok whether or not anything was removed, so the
  # success line has to be backed by a re-read.
  def test_unschedule_reports_a_delete_that_did_not_take
    runner = three_workspaces
    stub_scheduled_store('beta' => %w[CS0123ABCDEF])
    # Accept the delete but leave the status in place.
    @mock_client.define_singleton_method(:post_form) do |workspace, method, params = {}|
      @calls << { workspace: workspace.name, method: method, params: params }
      return { 'ok' => true } unless method == 'users.customStatus.list'

      { 'ok' => true, 'scheduled_statuses' => [{ 'id' => 'CS0123ABCDEF', 'text' => 'Dentist Appt' }] }
    end

    result, = run_status(['unschedule', 'CS0123ABCDEF', '-w', 'beta'], runner: runner)

    assert_equal 1, result
    assert_includes @err.string, 'is still scheduled'
    refute_includes @io.string, 'Cancelled'
  end

  # The delete went through and only the confirming read failed, so this is a
  # success with a caveat — not the exit 1 that would tell the user to go
  # cancel it again.
  def test_unschedule_qualifies_a_cancel_it_could_not_confirm
    runner = three_workspaces
    # Accept the delete, then fail the read that would have proved it.
    @mock_client.define_singleton_method(:post_form) do |workspace, method, params = {}|
      @calls << { workspace: workspace.name, method: method, params: params }
      raise Slk::ApiError.new('network error', code: :network_error) if method == 'users.customStatus.list'

      { 'ok' => true }
    end

    result, = run_status(['unschedule', 'CS0123ABCDEF', '-w', 'beta'], runner: runner)

    assert_equal 0, result
    assert_includes @err.string, 'could not confirm'
    assert_includes @err.string, 'network error'
  end

  def test_unschedule_rejects_a_blank_id
    result, = run_status(['unschedule', '  '])

    assert_equal 1, result
    assert_includes @err.string, 'Usage: slk status unschedule'
    assert_empty @mock_client.calls
  end

  def test_unschedule_continues_past_a_failing_workspace
    runner = three_workspaces
    stub_scheduled_store('alpha' => %w[CS0123ABCDEF], 'gamma' => %w[CS0123ABCDEF])
    fail_on_workspace('beta', 'status_not_found')

    result, = run_status(['unschedule', 'CS0123ABCDEF', '--all'], runner: runner)

    assert_equal 1, result
    assert_includes @io.string, 'Cancelled scheduled status on gamma'
    assert_includes @err.string, 'beta: status_not_found'
  end

  # `--end` swallowing nothing used to read as "no end wanted", quietly
  # scheduling a status with no expiry at all.
  def test_schedule_rejects_a_flag_with_no_value
    ['--end', '--start'].each do |flag|
      error = assert_raises(Slk::UsageError) do
        Slk::Commands::Status.new(['schedule', 'OOO', '--start', '2p', flag], runner: create_runner)
      end

      assert_includes error.message, "#{flag} requires a value"
    end
  end

  # ...and swallowing the *next flag* is the same mistake one token later.
  def test_schedule_rejects_a_flag_value_that_is_another_flag
    error = assert_raises(Slk::UsageError) do
      Slk::Commands::Status.new(%w[schedule OOO --start 2p --end --with-dnd], runner: create_runner)
    end

    assert_includes error.message, '--end requires a value'
  end

  def test_schedule_rejects_blank_text
    ['', '   '].each do |text|
      result, = run_status(['schedule', text, '1:30p-3:30p'])

      assert_equal 1, result
      assert_includes @err.string, 'Usage: slk status schedule'
    end

    assert_empty @mock_client.calls
  end

  # A Slack-side failure must not be reported as if the user mistyped the range.
  def test_schedule_reports_an_unconfirmed_response_as_an_api_failure
    @mock_client.stub('users.customStatus.schedule', { 'ok' => true })

    result, = run_status(['schedule', 'Dentist Appt', ':paw_prints:', '1:30p-3:30p'])

    assert_equal 1, result
    assert_includes @err.string, 'returned no scheduled status'
  end

  # --- getting: status, presence, DND and the pending schedule ---------------

  def stub_profile(text: 'Working', emoji: ':computer:', expiration: 0)
    @mock_client.stub('users.profile.get',
                      { 'ok' => true,
                        'profile' => { 'status_text' => text, 'status_emoji' => emoji,
                                       'status_expiration' => expiration } })
  end

  def stub_pending(*payloads)
    @mock_client.stub('users.customStatus.list', { 'ok' => true, 'scheduled_statuses' => payloads })
  end

  def stub_presence(presence, manual_away: false)
    @mock_client.stub('users.getPresence',
                      { 'ok' => true, 'presence' => presence, 'manual_away' => manual_away,
                        'online' => presence == 'active' })
  end

  def stub_snooze(until_time)
    @mock_client.stub('dnd.info',
                      { 'ok' => true, 'snooze_enabled' => true, 'snooze_endtime' => until_time.to_i,
                        'dnd_enabled' => false, 'next_dnd_start_ts' => 1, 'next_dnd_end_ts' => 1 })
  end

  def json_output = JSON.parse(@io.string)

  # The current status alone cannot say "and then what?", which is the thing
  # that decides whether to touch it.
  def test_get_status_lists_what_is_queued_next
    stub_profile
    stub_pending(scheduled_payload)

    result, = run_status([])

    assert_equal 0, result
    assert_includes @io.string, 'Working'
    assert_includes @io.string, 'Scheduled:'
    assert_includes @io.string, 'Dentist Appt'
  end

  # IDs are only useful to `unschedule`, and that reads from `status scheduled`.
  def test_get_status_omits_scheduled_ids
    stub_profile
    stub_pending(scheduled_payload)

    run_status([])

    refute_includes @io.string, 'CS0123ABCDEF'
  end

  def test_get_status_omits_the_section_when_nothing_is_queued
    stub_profile
    stub_pending

    run_status([])

    refute_includes @io.string, 'Scheduled:'
  end

  def test_get_status_lists_the_soonest_scheduled_status_first
    stub_profile
    stub_pending(scheduled_payload('text' => 'Later', 'date_scheduled' => Time.new(2026, 8, 4, 9, 0, 0).to_i),
                 scheduled_payload('text' => 'Sooner'))

    run_status([])

    assert_operator @io.string.index('Sooner'), :<, @io.string.index('Later')
  end

  def test_no_scheduled_skips_the_scheduled_lookup_but_keeps_presence_and_dnd
    stub_profile
    stub_pending(scheduled_payload)

    result, = run_status(['--no-scheduled'])

    assert_equal 0, result
    assert_includes @io.string, 'Working'
    assert_empty calls_to('users.customStatus.list')
    refute_empty calls_to('dnd.info')
  end

  def test_brief_skips_every_extra_lookup
    stub_profile
    stub_pending(scheduled_payload)
    stub_presence('away')

    result, = run_status(['--brief'])

    assert_equal 0, result
    assert_includes @io.string, 'Working'
    refute_includes @io.string, '[away]'
    assert_equal ['users.profile.get'], @mock_client.calls.map { |call| call[:method] }.uniq
  end

  # Under --quiet the lines are thrown away, so the calls would buy nothing.
  def test_quiet_skips_the_extra_lookups
    stub_profile
    stub_pending(scheduled_payload)

    run_status(['--quiet'])

    assert_empty calls_to('users.customStatus.list')
    assert_empty calls_to('dnd.info')
  end

  # --json writes to stdout even under --quiet, so its consumers still need
  # the parts only the extra calls can fill in.
  def test_quiet_json_still_gathers_the_details
    stub_profile
    stub_pending(scheduled_payload)

    run_status(['--quiet', '--json'])

    refute_empty calls_to('users.customStatus.list')
    refute_empty json_output.first['scheduled']
  end

  # --- presence and DND on the status line -----------------------------------

  # Away changes what happens to a message sent to you, which is what the
  # status is being read to find out.
  def test_get_status_marks_an_away_workspace
    stub_profile
    stub_presence('away', manual_away: true)

    run_status([])

    assert_includes @io.string, '[away]'
  end

  # Active is the default; printing it on every line would bury the one that
  # is not.
  def test_get_status_says_nothing_about_an_active_workspace
    stub_profile
    stub_presence('active')

    run_status([])

    refute_includes @io.string, '[away]'
    refute_includes @io.string, 'active'
  end

  def test_get_status_shows_when_dnd_lifts
    stub_profile
    stub_snooze(Time.now + (90 * 60))

    run_status([])

    # Run late in the day, 90 minutes on is tomorrow and gains a weekday.
    assert_match(/\[dnd until (?:[A-Z][a-z]{2} )?\d+:\d\d[ap]m\]/, @io.string)
  end

  # Unreachable with nothing set is still worth saying — it is the difference
  # between "nothing to report" and "nobody home".
  def test_get_status_labels_an_empty_status_too
    stub_profile(text: '', emoji: '')
    stub_presence('away')

    run_status([])

    assert_includes @io.string, '(no status set) [away]'
  end

  def test_get_status_survives_a_failed_dnd_lookup
    stub_profile
    @mock_client.stub('dnd.info', Slk::ApiError.new('account_inactive'))

    result, = run_status([])

    assert_equal 0, result
    assert_includes @io.string, 'Working'
    assert_includes @err.string, 'Could not read DND on test'
  end

  # The current status is what was asked for. Losing the addendum — an internal
  # endpoint, and the first thing to break — must not fail the command.
  def test_get_status_still_reports_the_status_when_the_schedule_lookup_fails
    stub_profile
    @mock_client.stub('users.customStatus.list', { 'ok' => true })

    result, = run_status([])

    assert_equal 0, result
    assert_includes @io.string, 'Working'
    assert_includes @err.string, 'Could not read scheduled statuses on test'
  end

  # The extra calls are optional; the status reads they would crowd out are
  # not, so a throttled run stops decorating rather than spending more.
  def test_get_status_stops_gathering_details_after_a_rate_limit
    stub_profile
    @mock_client.stub('users.getPresence', Slk::RateLimitError.new('ratelimited'))

    result, = run_status([], runner: three_workspaces)

    assert_equal 0, result
    assert_equal 1, calls_to('users.getPresence').size
    assert_empty calls_to('users.customStatus.list')
    assert_equal 3, calls_to('users.profile.get').size
  end

  # --- --json ----------------------------------------------------------------

  # A document whose shape changes with -w cannot be parsed by a script that
  # did not pass it, so a lone workspace is still an array.
  def test_json_is_always_an_array
    stub_profile
    stub_pending

    result, = run_status(['--json'])

    assert_equal 0, result
    assert_kind_of Array, json_output
    assert_equal 'test', json_output.first['workspace']
  end

  def test_json_carries_status_presence_dnd_and_schedule
    stub_profile(text: 'Working', emoji: ':computer:')
    stub_presence('away', manual_away: true)
    stub_snooze(Time.now + (90 * 60))
    stub_pending(scheduled_payload)

    run_status(['--json'])
    entry = json_output.first

    assert_equal 'Working', entry.dig('status', 'text')
    assert_equal 'away', entry.dig('presence', 'presence')
    assert entry.dig('presence', 'manual_away')
    assert entry.dig('dnd', 'active')
    assert_equal 'snooze', entry.dig('dnd', 'source')
    assert_equal 'CS0123ABCDEF', entry['scheduled'].first['id']
  end

  # Epoch alone makes a shell script do date arithmetic to print "until 3pm".
  def test_json_pairs_each_timestamp_with_an_iso_string
    stub_profile
    stub_pending(scheduled_payload)

    run_status(['--json'])
    scheduled = json_output.first['scheduled'].first

    assert_equal Time.new(2026, 8, 3, 13, 30, 0).to_i, scheduled['date_scheduled']
    assert_equal Time.new(2026, 8, 3, 13, 30, 0).iso8601, scheduled['starts_at']
  end

  # Reporting an unchecked DND as "off" would tell a statusline the opposite
  # of the truth, so "not checked" has its own value.
  def test_json_reports_skipped_lookups_as_null
    stub_profile

    run_status(['--json', '--brief'])
    entry = json_output.first

    assert_nil entry['presence']
    assert_nil entry['dnd']
    assert_nil entry['scheduled']
  end

  def test_json_reports_a_failed_lookup_as_null_not_empty
    stub_profile
    @mock_client.stub('users.customStatus.list', { 'ok' => true })

    run_status(['--json'])

    assert_nil json_output.first['scheduled']
  end

  def test_scheduled_json_lists_every_workspace
    stub_scheduled_store('alpha' => %w[CS_ALPHA], 'beta' => %w[CS_BETA])

    result, = run_status(['scheduled', '--json'], runner: three_workspaces)

    assert_equal 0, result
    listed = json_output.map { |entry| entry['workspace'] }

    assert_equal %w[alpha beta gamma], listed
    assert_equal 'CS_ALPHA', json_output.first['scheduled'].first['id']
    assert_empty json_output.last['scheduled']
  end

  def test_scheduled_json_keeps_a_failed_workspace_as_null
    stub_scheduled_store('alpha' => %w[CS_ALPHA])
    fail_on_workspace('beta')

    result, = run_status(['scheduled', '--json'], runner: three_workspaces)

    assert_equal 1, result
    assert_nil json_output[1]['scheduled']
    assert_includes @err.string, 'beta:'
  end

  def test_scheduled_lists_pending_statuses
    @mock_client.stub('users.customStatus.list',
                      { 'ok' => true, 'scheduled_statuses' => [scheduled_payload] })

    result, = run_status(['scheduled'])

    assert_equal 0, result
    assert_includes @io.string, 'CS0123ABCDEF'
    assert_includes @io.string, 'Dentist Appt'
  end

  # IDs are per-workspace, so an unlabelled list of them from several
  # workspaces gives no way to tell which `unschedule` would reach.
  def test_scheduled_labels_each_workspace_when_listing_more_than_one
    stub_scheduled_store('alpha' => %w[CS_ALPHA], 'beta' => %w[CS_BETA])

    result, = run_status(['scheduled'], runner: three_workspaces)

    assert_equal 0, result
    assert_includes @io.string, 'alpha'
    assert_includes @io.string, 'beta'
    assert_includes @io.string, 'CS_BETA'
  end

  def test_scheduled_reports_when_none_pending
    @mock_client.stub('users.customStatus.list', { 'ok' => true, 'scheduled_statuses' => [] })

    result, = run_status(['scheduled'])

    assert_equal 0, result
    assert_includes @io.string, '(none scheduled)'
  end

  def test_unschedule_deletes_by_id
    stub_scheduled_store('test' => %w[CS0123ABCDEF])

    result, = run_status(%w[unschedule CS0123ABCDEF])

    assert_equal 0, result
    assert_equal %w[CS0123ABCDEF], deleted_ids
  end

  def test_unschedule_without_id_errors
    result, = run_status(['unschedule'])

    assert_equal 1, result
    assert_includes @err.string, 'Usage: slk status unschedule'
  end

  # The scheduling keywords must not shadow ordinary status text.
  def test_plain_text_status_still_sets_status
    @mock_client.stub('users.profile.set', { 'ok' => true })

    _result, call = run_status(['Working', ':computer:'])

    assert_equal 'users.profile.set', call[:method]
  end
end
