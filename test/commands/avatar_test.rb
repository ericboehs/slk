# frozen_string_literal: true

require 'test_helper'

class AvatarCommandTest < Minitest::Test
  USER_ID = 'U0123ABCDEF'
  OTHER_ID = 'U0456GHIJKL'
  PUBLIC_IP = '93.184.216.34'

  def setup
    @mock_client = MockApiClient.new
    @io = StringIO.new
    @err = StringIO.new
    @output = Slk::Formatters::Output.new(io: @io, err: @err, color: false)
    @workspace = Slk::Models::Workspace.new(name: 'test', token: 'xoxc-test', cookie: 'xoxd-test')
    @cache_store = Slk::Services::CacheStore.new(paths: Slk::TestHelpers::TempPaths.new)
  end

  def test_prints_the_path_for_one_user
    with_temp_config do |dir|
      stub_avatar_profiles
      stub_http(http_success('PNG_DATA'))

      assert_equal 0, run_command([USER_ID])
      path = File.join(images_dir(dir), "avatar-#{USER_ID}.png")
      assert_equal "#{path}\n", @io.string
      assert_equal 'PNG_DATA', File.binread(path)
    end
  end

  def test_prints_id_and_path_for_several_users
    with_temp_config do |dir|
      stub_avatar_profiles
      stub_http(http_success('DATA'))

      assert_equal 0, run_command([USER_ID, OTHER_ID])
      lines = @io.string.lines.map(&:chomp)

      assert_equal ["#{USER_ID}\t#{File.join(images_dir(dir), "avatar-#{USER_ID}.png")}",
                    "#{OTHER_ID}\t#{File.join(images_dir(dir), "avatar-#{OTHER_ID}.png")}"], lines
    end
  end

  PNG = "\x89PNG\r\n\x1a\n".b.freeze

  def test_data_uri_replaces_the_path
    with_temp_config do
      stub_avatar_profiles
      stub_http(http_success(PNG))

      assert_equal 0, run_command([USER_ID, '--data-uri'])
      assert_equal "data:image/png;base64,#{[PNG].pack('m0')}\n", @io.string
    end
  end

  def test_data_uri_for_several_users_keeps_the_id_prefix
    with_temp_config do
      stub_avatar_profiles
      stub_http(http_success(PNG))

      assert_equal 0, run_command([USER_ID, OTHER_ID, '--data-uri'])
      lines = @io.string.lines.map(&:chomp)

      assert_equal 2, lines.size
      prefixes = ["#{USER_ID}\tdata:image/png;base64,", "#{OTHER_ID}\tdata:image/png;base64,"]
      lines.each { |line| assert(line.start_with?(*prefixes), "unexpected line: #{line}") }
    end
  end

  def test_json_reports_the_path_and_whether_it_was_cached
    with_temp_config do |dir|
      stub_avatar_profiles
      stub_http(http_success('PNG_DATA'))

      assert_equal 0, run_command([USER_ID, '--json'])
      first = JSON.parse(@io.string)
      assert_equal USER_ID, first['user_id']
      assert_equal File.join(images_dir(dir), "avatar-#{USER_ID}.png"), first['path']
      assert_equal 'image/png', first['mime']
      assert_equal 8, first['bytes']
      assert_equal false, first['cached']
      refute first.key?('data_uri')

      reset_output
      assert_equal 0, run_command([USER_ID, '--json'])
      assert_equal true, JSON.parse(@io.string)['cached']
    end
  end

  def test_json_includes_the_data_uri_only_when_asked
    with_temp_config do
      stub_avatar_profiles
      stub_http(http_success(PNG))

      assert_equal 0, run_command([USER_ID, '--json', '--data-uri'])
      json = JSON.parse(@io.string)

      assert_equal "data:image/png;base64,#{[PNG].pack('m0')}", json['data_uri']
    end
  end

  def test_json_with_several_users_returns_an_array
    with_temp_config do
      stub_avatar_profiles
      stub_http(http_success('DATA'))

      assert_equal 0, run_command([USER_ID, OTHER_ID, '--json'])
      parsed = JSON.parse(@io.string)

      assert_kind_of Array, parsed
      user_ids = parsed.map { |entry| entry['user_id'] }
      assert_equal [USER_ID, OTHER_ID], user_ids
    end
  end

  def test_refresh_downloads_again
    with_temp_config do |dir|
      stub_avatar_profiles
      stub_http(http_success('NEW'))
      path = write_avatar(dir, "#{USER_ID}.png", 'OLD')

      assert_equal 0, run_command([USER_ID])
      assert_equal 'OLD', File.binread(path)

      reset_output
      assert_equal 0, run_command([USER_ID, '--refresh'])
      assert_equal 'NEW', File.binread(path)
    end
  end

  def test_refresh_reports_the_avatar_as_not_cached
    with_temp_config do |dir|
      stub_avatar_profiles
      stub_http(http_success('NEW'))
      write_avatar(dir, "#{USER_ID}.png", 'OLD')

      assert_equal 0, run_command([USER_ID, '--refresh', '--json'])
      assert_equal false, JSON.parse(@io.string)['cached']
    end
  end

  def test_a_failed_refresh_reports_the_kept_copy_as_cached
    with_temp_config do |dir|
      stub_avatar_profiles
      stub_http(http_failure)
      write_avatar(dir, "#{USER_ID}.png", 'OLD')

      assert_equal 0, run_command([USER_ID, '--refresh', '--json'])
      json = JSON.parse(@io.string)

      assert_equal true, json['cached']
      assert_equal 'OLD', File.binread(json['path'])
    end
  end

  def test_resolves_an_handle_through_the_user_cache
    with_temp_config do
      @cache_store.set_user('test', USER_ID, 'alex', persist: false)
      stub_avatar_profiles
      stub_http(http_success('DATA'))

      assert_equal 0, run_command(['@alex'])
      assert @io.string.end_with?("avatar-#{USER_ID}.png\n")
    end
  end

  def test_without_a_target_uses_the_authenticated_user
    with_temp_config do
      @mock_client.stub('auth.test', { 'ok' => true, 'user_id' => USER_ID })
      stub_avatar_profiles
      stub_http(http_success('DATA'))

      assert_equal 0, run_command([])
      assert @io.string.end_with?("avatar-#{USER_ID}.png\n")
    end
  end

  def test_unresolvable_target_exits_nonzero
    with_temp_config do
      assert_equal 1, run_command(['@nobody'])
      assert_includes @err.string, 'Could not resolve user: @nobody'
    end
  end

  def test_user_without_an_avatar_exits_nonzero
    with_temp_config do
      @mock_client.stub('users.info', { 'ok' => true, 'user' => { 'id' => USER_ID, 'profile' => {} } })

      assert_equal 1, run_command([USER_ID])
      assert_includes @err.string, "No avatar found for #{USER_ID}"
    end
  end

  def test_json_for_a_user_without_an_avatar_exits_nonzero
    with_temp_config do
      @mock_client.stub('users.info', { 'ok' => true, 'user' => { 'id' => USER_ID, 'profile' => {} } })

      assert_equal 1, run_command([USER_ID, '--json'])
      assert_empty @io.string
      assert_includes @err.string, "No avatar found for #{USER_ID}"
    end
  end

  def test_api_error_for_a_user_exits_nonzero
    with_temp_config do
      @mock_client.stub('users.info', Slk::ApiError.new('user_not_found'))

      assert_equal 1, run_command([USER_ID])
      assert_includes @err.string, "No avatar found for #{USER_ID}"
    end
  end

  def test_help
    assert_equal 0, run_command(['--help'])
    assert_includes @io.string, 'slk avatar'
    assert_includes @io.string, '--data-uri'
    assert_includes @io.string, '--refresh'
  end

  def test_option_parsing
    command = build_command([USER_ID, '--refresh', '--no-cache', '--data-uri'])

    assert command.options[:refresh]
    assert command.options[:data_uri]
  end

  def test_unknown_option_exits_nonzero
    assert_equal 1, run_command(['--bogus'])
    assert_includes @err.string, 'Unknown option: --bogus'
  end

  private

  def run_command(args)
    reset_output
    command = build_command(args)
    return command.execute unless @http

    Addrinfo.stub(:getaddrinfo, ->(_host, *_args) { [addrinfo(PUBLIC_IP)] }) do
      Net::HTTP.stub(:new, StubHTTP.new(@http)) { command.execute }
    end
  end

  def addrinfo(ip)
    Addrinfo.new(Socket.sockaddr_in(0, ip))
  end

  def build_command(args)
    Slk::Commands::Avatar.new(args, runner: runner)
  end

  def reset_output
    @io.truncate(0)
    @io.rewind
    @err.truncate(0)
    @err.rewind
  end

  def runner
    @runner ||= begin
      runner = Slk::Runner.new(output: @output, api_client: @mock_client, cache_store: @cache_store)
      runner
    end.tap do |runner|
      runner.token_store.define_singleton_method(:workspace) { |_name = nil| nil }
      runner.token_store.define_singleton_method(:all_workspaces) { [] }
      runner.token_store.define_singleton_method(:empty?) { true }
      workspace = @workspace
      runner.define_singleton_method(:workspace) { |_name = nil| workspace }
    end
  end

  def images_dir(dir)
    File.join(dir, 'cache', 'slk', 'images')
  end

  def write_avatar(dir, filename, contents)
    FileUtils.mkdir_p(images_dir(dir))
    path = File.join(images_dir(dir), "avatar-#{filename}")
    File.binwrite(path, contents)
    path
  end

  # users.info answers per user, so one stub serves a multi-user command.
  def stub_avatar_profiles
    @mock_client.stub('users.info', lambda do |params|
      user_id = params[:user]
      { 'ok' => true,
        'user' => { 'id' => user_id,
                    'profile' => { 'image_72' => "https://avatars.example.com/#{user_id}.png" } } }
    end)
  end

  def http_success(body, content_type: 'image/png')
    response = Net::HTTPSuccess.allocate
    response.instance_variable_set(:@header, { 'content-type' => [content_type] })
    chunks = body.scan(/.{1,1024}/m)
    response.define_singleton_method(:read_body) do |&block|
      chunks.each { |chunk| block.call(chunk) }
      body
    end
    response
  end

  def http_failure
    response = Net::HTTPResponse::CODE_TO_OBJ['500'].allocate
    response.instance_variable_set(:@header, {})
    response
  end

  # The response a stubbed Net::HTTP hands back for the rest of the test.
  def stub_http(response)
    @http = response
  end

  class StubHTTP
    attr_accessor :use_ssl, :verify_mode, :cert_store, :open_timeout, :read_timeout, :ipaddr

    def initialize(response)
      @response = response
    end

    def request(_req)
      block_given? ? yield(@response) : @response
    end

    def use_ssl? = true
    def start = self
    def started? = true
  end
end
