# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'

class UploadCommandTest < Minitest::Test
  class FakeTty < StringIO
    def tty? = true
  end

  class FakeTransfer
    attr_reader :posts

    def initialize
      @posts = []
    end

    def post(url, bytes)
      @posts << [url, bytes]
    end
  end

  # Runs a block when the prompt is answered, i.e. after the preview was shown
  class HookedTty < FakeTty
    def initialize(answer, &hook)
      super(answer)
      @hook = hook
    end

    def gets(...)
      @hook.call
      super
    end
  end

  def setup
    @io = StringIO.new
    @err = StringIO.new
    @output = Slk::Formatters::Output.new(io: @io, err: @err, color: false)
    @mock_client = MockApiClient.new
    @transfer = FakeTransfer.new
    @workspace = Slk::Models::Workspace.new(name: 'acme', token: 'xoxc-test', cookie: 'xoxd-test')
    @dir = Dir.mktmpdir('slk-upload-test')
    @file = File.join(@dir, 'guide.pdf')
    File.binwrite(@file, "%PDF-1.7\nbytes")
    @mock_client.stub('files.getUploadURLExternal',
                      { 'ok' => true, 'upload_url' => 'https://files.slack.com/upload/v1/X', 'file_id' => 'F0CU3' })
    @mock_client.stub('files.completeUploadExternal', { 'ok' => true, 'files' => [{ 'id' => 'F0CU3' }] })
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def test_help_prints_usage
    cmd = build_command(['--help'])

    assert_equal 0, cmd.execute
    assert_includes @io.string, 'slk upload <target> <file>'
    assert_includes @io.string, '--title'
    assert_includes @io.string, '--dry-run'
  end

  def test_refuses_non_tty_without_yes
    cmd = build_command(['D123', @file], input: StringIO.new("y\n"))

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--yes'
    assert_empty @mock_client.calls
  end

  def test_refuses_all_workspaces
    cmd = build_command(['D123', @file, '--all', '--yes'])

    err = assert_raises(Slk::UsageError) { cmd.execute }
    assert_includes err.message, '--all'
  end

  def test_unknown_option_is_an_error
    cmd = build_command(['D123', @file, '--bogus', '--yes'])

    refute_equal 0, cmd.execute
    assert_includes @err.string, '--bogus'
    assert_empty @mock_client.calls
  end

  def test_requires_target_and_file
    err = assert_raises(Slk::UsageError) { build_command(%w[D123 --yes]).execute }
    assert_includes err.message, 'Usage: slk upload'
  end

  def test_missing_file
    err = assert_raises(Slk::UsageError) { build_command(['D123', File.join(@dir, 'nope.pdf'), '--yes']).execute }
    assert_includes err.message, 'No such file'
    assert_empty @mock_client.calls
  end

  def test_directory_is_not_a_file
    err = assert_raises(Slk::UsageError) { build_command(['D123', @dir, '--yes']).execute }
    assert_includes err.message, 'Not a regular file'
  end

  def test_unreadable_file
    File.chmod(0o000, @file)
    skip 'running as root, file stays readable' if File.readable?(@file)

    err = assert_raises(Slk::UsageError) { build_command(['D123', @file, '--yes']).execute }
    assert_includes err.message, "Can't read"
  ensure
    File.chmod(0o644, @file)
  end

  def test_path_that_is_no_longer_a_regular_file_when_opened
    File.stub(:file?, true) do
      err = assert_raises(Slk::UsageError) { build_command(['D123', @dir, '--yes']).execute }
      assert_includes err.message, 'Not a regular file'
    end
    assert_empty @mock_client.calls
  end

  # Windows refuses to open a folder; elsewhere the open handle is checked
  def test_folder_that_cannot_be_opened
    File.stub(:file?, true) do
      File.stub(:open, ->(*) { raise Errno::EISDIR }) do
        err = assert_raises(Slk::UsageError) { build_command(['D123', @dir, '--yes']).execute }
        assert_includes err.message, 'Not a regular file'
      end
    end
  end

  def test_opens_without_nonblock_on_windows_only
    cmd = build_command([])

    windows = Gem.stub(:win_platform?, true) { cmd.send(:open_flags) }
    elsewhere = Gem.stub(:win_platform?, false) { cmd.send(:open_flags) }

    assert_equal File::RDONLY | File::BINARY, windows
    assert_equal File::RDONLY | File::BINARY | File::NONBLOCK, elsewhere
  end

  def test_file_that_becomes_unreadable_before_it_is_opened
    File.chmod(0o000, @file)
    skip 'running as root, file stays readable' if File.readable?(@file)

    File.stub(:readable?, true) do
      err = assert_raises(Slk::UsageError) { build_command(['D123', @file, '--yes']).execute }
      assert_includes err.message, "Can't read"
    end
  ensure
    File.chmod(0o644, @file)
  end

  def test_file_that_vanishes_before_it_is_opened
    gone = File.join(@dir, 'gone.pdf')
    File.stub(:exist?, true) do
      File.stub(:file?, true) do
        File.stub(:readable?, true) do
          err = assert_raises(Slk::UsageError) { build_command(['D123', gone, '--yes']).execute }
          assert_includes err.message, 'No such file'
        end
      end
    end
  end

  def test_empty_file
    File.binwrite(@file, '')

    err = assert_raises(Slk::UsageError) { build_command(['D123', @file, '--yes']).execute }
    assert_includes err.message, 'empty'
  end

  def test_file_over_slack_limit
    File.stub(:size, Slk::Commands::Upload::MAX_BYTES + 1) do
      err = assert_raises(Slk::UsageError) { build_command(['D123', @file, '--yes']).execute }
      assert_includes err.message, '1.0 GB'
      assert_includes err.message, "Slack's limit"
    end
  end

  def test_yes_uploads_and_reports_file_id
    cmd = build_command(['D123', @file, 'Here', 'it', 'is', '--yes'])

    assert_equal 0, cmd.execute
    assert_equal [['https://files.slack.com/upload/v1/X', "%PDF-1.7\nbytes"]], @transfer.posts
    params = completion_params
    assert_equal 'D123', params[:channel_id]
    assert_equal 'Here it is', params[:initial_comment]
    assert_equal [{ 'id' => 'F0CU3', 'title' => 'guide.pdf' }], JSON.parse(params[:files])
    assert_includes @io.string, 'Uploaded guide.pdf to acme/D123 [F0CU3]'
    refute_includes @io.string, 'Workspace:' # --yes skips the preview
  end

  def test_upload_without_comment_omits_it
    assert_equal 0, build_command(['D123', @file, '--yes']).execute

    refute completion_params.key?(:initial_comment)
  end

  def test_title_option
    assert_equal 0, build_command(['D123', @file, '--title', 'ePAS guide', '--yes']).execute

    assert_equal [{ 'id' => 'F0CU3', 'title' => 'ePAS guide' }], JSON.parse(completion_params[:files])
  end

  def test_thread_url_uploads_into_the_thread
    url = 'https://acme.slack.com/archives/C123/p1764878120441900'

    assert_equal 0, build_command([url, @file, '--yes']).execute

    params = completion_params
    assert_equal 'C123', params[:channel_id]
    assert_equal '1764878120.441900', params[:thread_ts]
    assert_includes @io.string, '(thread 1764878120.441900)'
  end

  def test_thread_option
    assert_equal 0, build_command(['C123', @file, '--thread', '1764878120.441900', '--yes']).execute

    assert_equal '1764878120.441900', completion_params[:thread_ts]
  end

  def test_invalid_thread_option
    err = assert_raises(Slk::UsageError) { build_command(['C123', @file, '-t', 'nope', '--yes']).execute }
    assert_includes err.message, 'Invalid thread timestamp'
  end

  def test_dry_run_previews_without_calling_api
    @cache_channels = { 'C123' => 'dev' }
    cmd = build_command(['#dev', @file, 'FYI', '--title', 'Guide', '--dry-run'])

    assert_equal 0, cmd.execute
    assert_empty @mock_client.calls
    assert_empty @transfer.posts
    assert_includes @io.string, 'Workspace: acme'
    assert_includes @io.string, '#dev (C123)'
    assert_includes @io.string, 'File:      guide.pdf (14 B)'
    assert_includes @io.string, 'Title:     Guide'
    assert_includes @io.string, '  FYI'
    assert_includes @io.string, 'nothing uploaded'
  end

  def test_dry_run_json
    cmd = build_command(['D123', @file, 'FYI', '--dry-run', '--json'])

    assert_equal 0, cmd.execute
    json = JSON.parse(@io.string)
    assert_equal true, json['dry_run']
    assert_equal 'acme', json['workspace']
    assert_equal 'D123', json['channel_id']
    assert_equal 'guide.pdf', json['file']
    assert_equal 14, json['bytes']
    assert_equal 'guide.pdf', json['title']
    assert_equal 'FYI', json['comment']
    assert_nil json['thread_ts']
  end

  def test_json_result_after_upload
    assert_equal 0, build_command(['D123', @file, '--yes', '--json']).execute

    json = JSON.parse(@io.string)
    assert_equal false, json['dry_run']
    assert_equal true, json['ok']
    assert_equal 'F0CU3', json['file_id']
  end

  def test_tty_prompt_yes_uploads
    cmd = build_command(['D123', @file], input: FakeTty.new("y\n"))

    assert_equal 0, cmd.execute
    assert_includes @io.string, 'File:      guide.pdf'
    assert_includes @io.string, 'Upload this file? [y/N]'
    assert_equal 1, @transfer.posts.size
  end

  def test_tty_prompt_no_cancels
    cmd = build_command(['D123', @file], input: FakeTty.new("n\n"))

    assert_equal 1, cmd.execute
    assert_empty @mock_client.calls
    assert_empty @transfer.posts
  end

  def test_uploads_the_confirmed_file_even_if_the_path_is_swapped_after_the_prompt
    skip 'Windows cannot rename over an open file' if Gem.win_platform?
    other = File.join(@dir, 'other.bin')
    File.binwrite(other, 'SWAPPED-IN CONTENT')
    input = HookedTty.new("y\n") { File.rename(other, @file) }

    assert_equal 0, build_command(['D123', @file], input: input).execute
    assert_equal [['https://files.slack.com/upload/v1/X', "%PDF-1.7\nbytes"]], @transfer.posts
  end

  def test_refuses_a_file_that_grew_after_it_was_confirmed
    input = HookedTty.new("y\n") { File.open(@file, 'ab') { |f| f.write('MORE') } }

    err = assert_raises(Slk::UsageError) { build_command(['D123', @file], input: input).execute }
    assert_includes err.message, 'changed after it was confirmed'
    assert_empty @transfer.posts
  end

  def test_refuses_a_file_that_shrank_after_it_was_confirmed
    input = HookedTty.new("y\n") { File.binwrite(@file, 'x') }

    err = assert_raises(Slk::UsageError) { build_command(['D123', @file], input: input).execute }
    assert_includes err.message, 'changed after it was confirmed'
    assert_empty @transfer.posts
  end

  def test_preview_escapes_control_characters_so_they_cannot_fake_a_line
    title = "Notes\nTarget:    #general (C999)\e[2K"
    cmd = build_command(['D123', @file, "hi\e]0;x\a", '--title', title, '--dry-run'])

    assert_equal 0, cmd.execute
    lines = @io.string.lines.map(&:chomp)
    assert_equal 1, lines.count { |l| l.start_with?('Target:') }, @io.string
    assert_includes lines, 'Title:     Notes\nTarget:    #general (C999)\e[2K'
    assert_includes lines, '  hi\e]0;x\a'
    refute_includes @io.string, "\e"
  end

  def test_preview_escapes_direction_and_zero_width_characters
    cmd = build_command(['D123', @file, '--title', "annual\u202Efdp.exe\u200B", '--dry-run'])

    assert_equal 0, cmd.execute
    assert_includes @io.string.lines.map(&:chomp), 'Title:     annual\u202Efdp.exe\u200B'
  end

  def test_success_line_escapes_the_file_name
    skip 'Windows file names cannot hold control characters' if Gem.win_platform?
    file = File.join(@dir, "a\e[2Kb.pdf")
    File.binwrite(file, 'bytes')

    assert_equal 0, build_command(['D123', file, '--yes']).execute
    assert_includes @io.string, 'Uploaded a\e[2Kb.pdf to acme/D123 [F0CU3]'
  end

  def test_json_on_a_tty_shows_the_preview_and_prompt_on_stderr
    cmd = build_command(['D123', @file, '--json'], input: FakeTty.new("y\n"))

    assert_equal 0, cmd.execute
    assert_includes @err.string, 'File:      guide.pdf (14 B)'
    assert_includes @err.string, 'Upload this file? [y/N]'
    json = JSON.parse(@io.string)
    assert_equal true, json['ok']
  end

  def test_missing_file_id_in_response_still_reports
    @mock_client.stub('files.completeUploadExternal', { 'ok' => true })

    assert_equal 0, build_command(['D123', @file, '--yes']).execute
    assert_includes @io.string, 'Uploaded guide.pdf to acme/D123'
    refute_includes @io.string, '['
  end

  def test_no_workspace_configured
    @no_primary = true

    err = assert_raises(Slk::ConfigError) { build_command(['D123', @file, '--yes']).execute }
    assert_includes err.message, 'No workspace'
  end

  def test_human_sizes
    cmd = build_command([])

    assert_equal '512 B', cmd.send(:human_size, 512)
    assert_equal '343.7 KB', cmd.send(:human_size, 351_913)
    assert_equal '5.0 MB', cmd.send(:human_size, 5 * (1024**2))
    assert_equal '2.0 GB', cmd.send(:human_size, 2 * (1024**3))
  end

  private

  def completion_params
    @mock_client.calls.find { |c| c[:method] == 'files.completeUploadExternal' }[:params]
  end

  def build_command(args, input: StringIO.new)
    Slk::Commands::Upload.new(args, runner: build_runner, input: input)
  end

  def build_runner
    ws = @workspace
    channels = @cache_channels || {}
    no_primary = @no_primary
    client = @mock_client
    transfer = @transfer

    config = Object.new
    config.define_singleton_method(:primary_workspace) { no_primary ? nil : ws.name }
    config.define_singleton_method(:on_warning=) { |_| nil }

    token_store = Object.new
    token_store.define_singleton_method(:workspace) do |name|
      raise Slk::ConfigError, "Unknown workspace: #{name}" if name && name != ws.name

      ws
    end
    token_store.define_singleton_method(:empty?) { false }
    token_store.define_singleton_method(:on_warning=) { |_| nil }

    cache_store = Object.new
    cache_store.define_singleton_method(:get_channel_id) { |_w, name| channels.key(name) }
    cache_store.define_singleton_method(:get_channel_name) { |_w, id| channels[id] }
    cache_store.define_singleton_method(:on_warning=) { |_| nil }

    preset_store = Object.new
    preset_store.define_singleton_method(:on_warning=) { |_| nil }

    runner = Slk::Runner.new(output: @output, config: config, token_store: token_store, api_client: client,
                             cache_store: cache_store, preset_store: preset_store)
    runner.define_singleton_method(:files_api) do |name = nil|
      Slk::Api::Files.new(client, token_store.workspace(name), transfer: transfer)
    end
    runner
  end
end
