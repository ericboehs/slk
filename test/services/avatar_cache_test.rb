# frozen_string_literal: true

require 'test_helper'

class AvatarCacheTest < Minitest::Test
  USER_ID = 'U0123ABCDEF'
  PUBLIC_IP = '93.184.216.34'

  PNG = "\x89PNG\r\n\x1a\n".b.freeze

  def setup
    @mock_client = MockApiClient.new
  end

  def test_fetch_downloads_avatar_and_returns_path
    with_temp_config do |dir|
      stub_avatar_profile
      captured = []
      with_stub_http(http_success(PNG), capture: captured) do
        path = build_cache.fetch(workspace, USER_ID)

        assert_equal File.join(images_dir(dir), "avatar-#{USER_ID}.png"), path
        assert_equal PNG, File.binread(path)
        assert_equal ['/avatar-72.png'], captured
      end
    end
  end

  def test_fetch_returns_cached_path_without_asking_slack
    with_temp_config do |dir|
      write_avatar(dir, "#{USER_ID}.jpg", 'CACHED')

      path = build_cache.fetch(workspace, USER_ID)

      assert_equal File.join(images_dir(dir), "avatar-#{USER_ID}.jpg"), path
      assert_empty @mock_client.calls
    end
  end

  def test_fetch_prefers_image_72_then_falls_back
    with_temp_config do |dir|
      stub_profile_avatars('image_72' => '', 'image_48' => '', 'image_192' => 'https://avatars.example.com/large.png')
      captured = []
      with_stub_http(http_success(PNG), capture: captured) do
        build_cache.fetch(workspace, USER_ID)

        assert_equal ['/large.png'], captured
      end
      assert File.exist?(File.join(images_dir(dir), "avatar-#{USER_ID}.png"))
    end
  end

  def test_fetch_picks_the_first_filled_size
    with_temp_config do
      stub_avatar_profile
      captured = []
      with_stub_http(http_success(PNG), capture: captured) do
        build_cache.fetch(workspace, USER_ID)
      end

      assert_equal ['/avatar-72.png'], captured
    end
  end

  def test_refresh_replaces_an_avatar_with_a_different_extension
    with_temp_config do |dir|
      write_avatar(dir, "#{USER_ID}.jpg", 'OLD')
      stub_avatar_profile
      with_stub_http(http_success(PNG)) do
        path = build_cache.fetch(workspace, USER_ID, refresh: true)

        assert path.end_with?('.png')
        assert_equal PNG, File.binread(path)
      end
      refute File.exist?(File.join(images_dir(dir), "avatar-#{USER_ID}.jpg")), 'stale jpg should be removed'
    end
  end

  def test_refresh_keeps_the_cached_copy_when_the_download_fails
    with_temp_config do |dir|
      write_avatar(dir, "#{USER_ID}.jpg", 'OLD')
      stub_avatar_profile
      with_stub_http(http_failure(500)) do
        path = build_cache.fetch(workspace, USER_ID, refresh: true)

        assert path.end_with?('.jpg')
        assert_equal 'OLD', File.binread(path)
      end
    end
  end

  def test_fetch_returns_nil_when_the_user_has_no_avatar
    with_temp_config do |dir|
      @mock_client.stub('users.info', { 'ok' => true, 'user' => { 'id' => USER_ID, 'profile' => {} } })

      assert_nil build_cache.fetch(workspace, USER_ID)
      refute Dir.exist?(images_dir(dir)), 'a user with no avatar should not create the cache directory'
    end
  end

  def test_fetch_returns_nil_when_users_info_has_no_profile
    with_temp_config do
      @mock_client.stub('users.info', { 'ok' => true })

      assert_nil build_cache.fetch(workspace, USER_ID)
    end
  end

  def test_rejects_bad_user_ids
    with_temp_config do
      cache = build_cache

      [nil, '', 'U1', '../../etc/passwd', 'U0123ABCDEF/../x', 'u0123abcdef', 'X0123ABCDEF'].each do |user_id|
        assert_nil cache.fetch(workspace, user_id), "expected #{user_id.inspect} to be refused"
        assert_nil cache.cached_path(user_id)
      end
      assert_empty @mock_client.calls
    end
  end

  def test_rejects_non_https_avatar_url
    with_temp_config do |dir|
      stub_profile_avatars('image_72' => 'http://avatars.example.com/a.png')

      assert_nil build_cache.fetch(workspace, USER_ID)
      refute Dir.exist?(images_dir(dir)) && Dir.children(images_dir(dir)).any?
    end
  end

  def test_refuses_an_unparseable_avatar_url
    with_temp_config do
      stub_profile_avatars('image_72' => 'https://avatars.example.com/bad uri.png')

      assert_nil build_cache.fetch(workspace, USER_ID)
    end
  end

  def test_ignores_an_unparseable_redirect
    with_temp_config do
      stub_avatar_profile

      with_stub_http_sequence([http_redirect('http://[bad')]) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_refuses_a_redirect_to_http
    with_temp_config do
      stub_avatar_profile

      with_stub_http_sequence([http_redirect('http://avatars.example.com/a.png')]) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_follows_https_redirects
    with_temp_config do |dir|
      stub_avatar_profile
      sequence = [http_redirect('https://cdn.example.com/final.png'), http_success(PNG)]

      with_stub_http_sequence(sequence) do
        path = build_cache.fetch(workspace, USER_ID)

        assert_equal File.join(images_dir(dir), "avatar-#{USER_ID}.png"), path
        assert_equal PNG, File.binread(path)
      end
    end
  end

  def test_gives_up_after_too_many_redirects
    with_temp_config do
      stub_avatar_profile
      hops = Array.new(Slk::Services::AvatarCache::MAX_REDIRECTS + 1) do |idx|
        http_redirect("https://cdn.example.com/hop#{idx}.png")
      end

      with_stub_http_sequence(hops) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_refuses_a_body_over_the_size_limit
    with_temp_config do
      stub_avatar_profile
      oversized = 'x' * (Slk::Services::AvatarCache::MAX_BYTES + 1)

      with_stub_http(http_success(oversized)) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_stops_reading_an_oversized_body_before_the_end
    with_temp_config do
      stub_avatar_profile
      read = 0
      oversized = 'x' * (Slk::Services::AvatarCache::MAX_BYTES * 4)

      with_stub_http(http_success(oversized, on_chunk: ->(_chunk) { read += 1 })) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
      assert_operator read, :<, Slk::Services::AvatarCache::MAX_BYTES * 4 / 1024,
                      'the download should be abandoned, not read to the end'
    end
  end

  def test_refuses_a_non_image_content_type
    with_temp_config do
      stub_avatar_profile

      with_stub_http(http_success('<html></html>', content_type: 'text/html')) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_refuses_an_empty_body
    with_temp_config do
      stub_avatar_profile

      with_stub_http(http_success('')) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_returns_nil_on_a_network_error
    with_temp_config do
      stub_avatar_profile

      with_stub_http_error(Errno::ECONNREFUSED) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_unwinds_past_http_request_so_reading_body_cannot_drain_the_rest
    with_temp_config do
      stub_avatar_profile
      socket = FakeBodySocket.new(chunk_size: 8192, chunks: 128)
      response = streaming_success(socket, content_length: 8192 * 128)

      with_streaming_http(response, socket) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end

      assert_operator socket.chunks_served, :<=, (Slk::Services::AvatarCache::MAX_BYTES / 8192) + 2,
                      'the body should be abandoned instead of drained by reading_body'
    end
  end

  def test_refuses_a_host_that_resolves_to_a_private_address
    with_temp_config do |dir|
      stub_avatar_profile

      with_stub_http(http_success('DATA'), dns: ['10.1.2.3']) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
      refute Dir.exist?(images_dir(dir)), 'a refused host should not create the cache directory'
    end
  end

  def test_refuses_a_host_with_one_public_and_one_private_address
    with_temp_config do
      stub_avatar_profile

      with_stub_http(http_success('DATA'), dns: %w[93.184.216.34 127.0.0.1]) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_refuses_a_host_on_the_local_network
    ['169.254.1.1', '192.168.1.10', '::1', 'fe80::1', 'fd00::1'].each do |address|
      with_temp_config do
        stub_avatar_profile

        with_stub_http(http_success('DATA'), dns: [address]) do
          assert_nil build_cache.fetch(workspace, USER_ID), "expected #{address} to be refused"
        end
      end
    end
  end

  def test_rejects_special_ranges_and_checks_embedded_gateways
    cache = build_cache
    %w[::7f00:1 2001::1 64:ff9b:1::1 fec0::1 192.88.99.1 2002:7f00:1::1 ::ffff:127.0.0.1].each do |ip|
      refute cache.send(:public_address?, ip), ip
    end
    assert cache.send(:public_address?, '2002:808:808::1')
  end

  def test_only_accepts_standard_https_port
    cache = build_cache
    assert cache.send(:https_uri, 'https://example.com:443/image')
    assert_nil cache.send(:https_uri, 'https://example.com:8443/image')
  end

  def test_pins_the_socket_to_the_address_it_validated
    with_temp_config do
      stub_avatar_profile
      clients = []

      with_stub_http(http_success(PNG), clients: clients) do
        build_cache.fetch(workspace, USER_ID)
      end

      assert_equal PUBLIC_IP, clients.last.ipaddr,
                   'the connection should be pinned to the resolved address'
      assert_equal 'avatars.slack-edge.com', clients.last.address,
                   'the host should be kept for SNI, certificate checks, and Host'
    end
  end

  def test_refuses_documentation_and_translation_ranges
    ['192.0.2.10', '198.51.100.10', '203.0.113.10', '64:ff9b::93.184.216.34', '100::1'].each do |address|
      with_temp_config do
        stub_avatar_profile

        with_stub_http(http_success('DATA'), dns: [address]) do
          assert_nil build_cache.fetch(workspace, USER_ID), "expected #{address} to be refused"
        end
      end
    end
  end

  def test_refuses_a_redirect_to_a_private_address
    with_temp_config do |dir|
      stub_avatar_profile
      sequence = [http_redirect('https://internal.example.com/final.png'), http_success('FINAL')]
      # Only the second hop resolves somewhere private.
      resolver = lambda do |host|
        [addrinfo(host == 'internal.example.com' ? '10.0.0.5' : PUBLIC_IP)]
      end

      with_stub_http_sequence(sequence, dns: resolver) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
      refute Dir.exist?(images_dir(dir)), 'a refused host should not create the cache directory'
    end
  end

  def test_refuses_a_host_that_does_not_resolve
    with_temp_config do
      stub_avatar_profile

      with_stub_http(http_success('DATA'), dns: ->(_host) { raise SocketError, 'no such host' }) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_interrupted_rename_removes_temp_file
    Dir.mktmpdir do |dir|
      File.stub(:rename, ->(*) { raise 'interrupted' }) do
        assert_raises(RuntimeError) { build_cache.send(:write_temp_file, File.join(dir, 'image.png'), 'data') }
      end
      assert_empty Dir.children(dir)
    end
  end

  def test_mismatched_signature_is_not_cached
    with_temp_config do |dir|
      stub_avatar_profile
      with_stub_http(http_success('GIF89a', content_type: 'image/png')) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
      refute_path_exists File.join(images_dir(dir), "avatar-#{USER_ID}.png")
    end
  end

  def test_returns_nil_when_the_file_cannot_be_written
    with_temp_config do |dir|
      stub_avatar_profile

      File.stub(:open, ->(*_args) { raise Errno::EACCES, 'denied' }) do
        with_stub_http(http_success(PNG)) do
          assert_nil build_cache.fetch(workspace, USER_ID)
        end
      end
      refute File.exist?(File.join(images_dir(dir), "avatar-#{USER_ID}.png"))
    end
  end

  def test_returns_nil_when_the_cache_directory_cannot_be_created
    with_temp_config do |dir|
      FileUtils.mkdir_p(File.dirname(images_dir(dir)))
      File.write(images_dir(dir), 'not a directory')
      stub_avatar_profile

      with_stub_http(http_success(PNG)) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
    end
  end

  def test_a_stale_file_that_cannot_be_removed_does_not_fail_the_refresh
    with_temp_config do |dir|
      stale = write_avatar(dir, "#{USER_ID}.jpg", 'OLD')
      stub_avatar_profile

      FileUtils.stub(:rm_f, ->(*_args) { raise Errno::EACCES, 'denied' }) do
        with_stub_http(http_success(PNG)) do
          assert build_cache.fetch(workspace, USER_ID, refresh: true).end_with?('.png')
        end
      end
      assert_equal 'OLD', File.binread(stale)
    end
  end

  def test_refuses_a_symlinked_images_directory
    with_temp_config do |dir|
      elsewhere = File.join(dir, 'elsewhere')
      FileUtils.mkdir_p(elsewhere)
      FileUtils.mkdir_p(File.dirname(images_dir(dir)))
      File.symlink(elsewhere, images_dir(dir))
      stub_avatar_profile

      with_stub_http(http_success(PNG)) do
        assert_nil build_cache.fetch(workspace, USER_ID)
      end
      assert_empty Dir.children(elsewhere), 'nothing should be written through the symlink'
    end
  end

  def test_data_uri_ignores_a_symlink
    with_temp_config do |dir|
      link_dir = images_dir(dir)
      FileUtils.mkdir_p(link_dir)
      target = File.join(dir, 'elsewhere.png')
      File.write(target, 'NOT_OURS')
      link = File.join(link_dir, "avatar-#{USER_ID}.png")
      File.symlink(target, link)

      assert_nil build_cache.data_uri(link)
    end
  end

  def test_writes_the_avatar_0600_inside_a_0700_directory
    skip 'File permissions not applicable on Windows' if Gem.win_platform?

    with_temp_config do |dir|
      stub_avatar_profile
      with_stub_http(http_success(PNG)) do
        path = build_cache.fetch(workspace, USER_ID)

        assert_equal 0o600, File.stat(path).mode & 0o777
      end
      assert_equal 0o700, File.stat(images_dir(dir)).mode & 0o777
    end
  end

  # bin/slk sets Encoding.default_internal to UTF-8, and a text-mode write of
  # a PNG's bytes then raised and left a .tmp file behind every time.
  def test_writes_binary_bytes_when_default_internal_is_utf8
    png = "\x89PNG\r\n\x1a\n\x00\xff".b
    saved = Encoding.default_internal
    with_temp_config do |dir|
      stub_avatar_profile
      with_stub_http(http_success(png)) do
        Encoding.default_internal = Encoding::UTF_8
        path = build_cache.fetch(workspace, USER_ID)

        assert_equal png, File.binread(path)
      ensure
        Encoding.default_internal = saved
      end
      assert_empty Dir.glob(File.join(images_dir(dir), '*.tmp'))
    end
  end

  # File::BINARY is 0 on POSIX, so it is shadowed with a Windows-like value for
  # the length of this test: the write flags must not ask for it now that
  # binmode: true does the same job.
  def test_write_flags_do_not_include_file_binary
    refute File.const_defined?(:BINARY, false)
    File.const_set(:BINARY, 0x8000)

    assert_equal 0, build_cache.send(:temp_file_flags) & 0x8000
  ensure
    File.send(:remove_const, :BINARY) if File.const_defined?(:BINARY, false)
  end

  def test_cached_path_ignores_an_empty_file
    with_temp_config do |dir|
      write_avatar(dir, "#{USER_ID}.png", '')

      assert_nil build_cache.cached_path(USER_ID)
    end
  end

  def test_cached_path_ignores_a_symlink
    with_temp_config do |dir|
      link_dir = images_dir(dir)
      FileUtils.mkdir_p(link_dir)
      target = File.join(dir, 'elsewhere.png')
      File.write(target, 'NOT_OURS')
      File.symlink(target, File.join(link_dir, "avatar-#{USER_ID}.png"))

      assert_nil build_cache.cached_path(USER_ID)
    end
  end

  def test_data_uri_encodes_the_cached_file
    with_temp_config do |dir|
      png = "\x89PNG\r\n\x1a\n".b
      path = write_avatar(dir, "#{USER_ID}.png", png)
      assert_equal "data:image/png;base64,#{[png].pack('m0')}", build_cache.data_uri(path)
      File.binwrite(path, 'GIF89a')
      assert_nil build_cache.data_uri(path)
    end
  end

  def test_data_uri_is_nil_when_the_file_cannot_be_read
    with_temp_config do |dir|
      path = write_avatar(dir, "#{USER_ID}.png", 'PNG_DATA')

      File.stub(:binread, ->(*_args) { raise Errno::EACCES, 'denied' }) do
        assert_nil build_cache.data_uri(path)
      end
    end
  end

  def test_data_uri_is_nil_for_a_missing_or_unknown_file
    with_temp_config do |dir|
      cache = build_cache
      odd = write_avatar(dir, "#{USER_ID}.bmp", 'BMP')

      assert_nil cache.data_uri(File.join(images_dir(dir), 'nope.png'))
      assert_nil cache.data_uri(nil)
      assert_nil cache.data_uri(odd)
    end
  end

  def test_mime_type_maps_the_cached_extensions
    cache = build_cache

    assert_equal 'image/jpeg', cache.mime_type('/tmp/avatar-U1.jpg')
    assert_equal 'image/jpeg', cache.mime_type('/tmp/avatar-U1.jpeg')
    assert_equal 'image/png', cache.mime_type('/tmp/avatar-U1.png')
    assert_equal 'image/webp', cache.mime_type('/tmp/avatar-U1.webp')
    assert_equal 'image/gif', cache.mime_type('/tmp/avatar-U1.gif')
    assert_nil cache.mime_type('/tmp/avatar-U1.bmp')
  end

  def test_debug_reports_the_cached_file
    with_temp_config do
      stub_avatar_profile
      messages = []
      cache = Slk::Services::AvatarCache.new(
        api_client: @mock_client, on_debug: ->(message) { messages << message }
      )

      with_stub_http(http_success(PNG)) do
        cache.fetch(workspace, USER_ID)
      end

      assert(messages.any? { |message| message.include?("avatar-#{USER_ID}.png") })
    end
  end

  private

  def build_cache
    Slk::Services::AvatarCache.new(api_client: @mock_client)
  end

  def workspace
    Slk::Models::Workspace.new(name: 'test', token: 'xoxc-test', cookie: 'xoxd-test')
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

  def stub_avatar_profile
    stub_profile_avatars(
      'image_72' => 'https://avatars.slack-edge.com/avatar-72.png',
      'image_48' => 'https://avatars.slack-edge.com/avatar-48.png'
    )
  end

  def stub_profile_avatars(avatars)
    @mock_client.stub('users.info', {
                        'ok' => true,
                        'user' => { 'id' => USER_ID, 'profile' => avatars }
                      })
  end

  def http_success(body, content_type: 'image/png', on_chunk: nil)
    response = Net::HTTPSuccess.allocate
    response.instance_variable_set(:@header, { 'content-type' => [content_type] })
    chunks = body.scan(/.{1,1024}/m)
    response.define_singleton_method(:read_body) do |&block|
      chunks.each do |chunk|
        on_chunk&.call(chunk)
        block.call(chunk)
      end
      body
    end
    response
  end

  def http_redirect(location)
    response = Net::HTTPFound.allocate
    response.instance_variable_set(:@header, { 'location' => [location] })
    response
  end

  def http_failure(code)
    response = Net::HTTPResponse::CODE_TO_OBJ[code.to_s].allocate
    response.instance_variable_set(:@header, {})
    response
  end

  def addrinfo(ip)
    Addrinfo.new(Socket.sockaddr_in(0, ip))
  end

  def with_stub_http(response, capture: nil, dns: [PUBLIC_IP], clients: nil, &)
    with_stub_http_sequence([response], capture: capture, dns: dns, clients: clients, &)
  end

  def with_stub_http_sequence(responses, capture: nil, dns: [PUBLIC_IP], clients: nil, &block)
    index = 0
    handler = lambda do |request|
      capture&.push(request.path)
      result = responses[[index, responses.size - 1].min]
      index += 1
      result
    end
    factory = lambda do |address, port|
      client = StubHTTP.new(handler)
      client.address = address
      client.port = port
      clients&.push(client)
      client
    end
    resolver = dns.respond_to?(:call) ? dns : ->(_host) { dns.map { |ip| addrinfo(ip) } }

    Addrinfo.stub(:getaddrinfo, ->(host, *_args) { resolver.call(host) }) do
      Net::HTTP.stub(:new, factory, &block)
    end
  end

  # Drives the real Net::HTTPResponse#reading_body, which runs `yield` and
  # then `self.body`. A throw caught inside the block would therefore be
  # followed by a full body read; this stub proves the throw escapes
  # http.request instead.
  def with_streaming_http(response, socket, &block)
    stub = StreamingStubHTTP.new(response, socket)

    Addrinfo.stub(:getaddrinfo, ->(_host, *_args) { [addrinfo(PUBLIC_IP)] }) do
      Net::HTTP.stub(:new, stub, &block)
    end
  end

  # A real 200 response carrying image/png whose body comes from FakeBodySocket.
  def streaming_success(socket, content_length:)
    response = Net::HTTPOK.allocate
    response.instance_variable_set(:@header, {
                                     'content-type' => ['image/png'],
                                     'content-length' => [content_length.to_s]
                                   })
    response.instance_variable_set(:@socket, socket)
    response
  end

  def with_stub_http_error(error_class, &block)
    stubbed = StubHTTP.new(->(_request) { raise error_class })

    Addrinfo.stub(:getaddrinfo, ->(_host, *_args) { [addrinfo(PUBLIC_IP)] }) do
      Net::HTTP.stub(:new, stubbed, &block)
    end
  end

  # Fake HTTP client that delegates request() to a lambda
  class StubHTTP
    attr_accessor :use_ssl, :verify_mode, :cert_store, :open_timeout, :read_timeout,
                  :address, :port, :ipaddr

    def initialize(handler)
      @handler = handler
    end

    def request(req)
      response = @handler.call(req)
      block_given? ? yield(response) : response
    end

    def use_ssl? = true
    def start = self
    def started? = true
  end

  # Behaves like Net::HTTP#request for a streaming response.
  class StreamingStubHTTP < StubHTTP
    def initialize(response, socket)
      super(nil)
      @response = response
      @socket = socket
    end

    def request(_req)
      @response.reading_body(@socket, true) { yield @response }
    end
  end

  # Stands in for the socket Net::HTTPResponse#read_body reads from, so a test
  # can count how much of the body was actually pulled off the wire.
  class FakeBodySocket
    attr_reader :chunks_served

    def initialize(chunk_size:, chunks:)
      @chunk = 'x' * chunk_size
      @chunk_size = chunk_size
      @chunks = chunks
      @chunks_served = 0
    end

    def closed? = false

    def read(length, dest, _ignore_eof = nil)
      while length.positive? && @chunks_served < @chunks
        chunk = @chunk.byteslice(0, [length, @chunk_size].min)
        dest << chunk
        @chunks_served += 1
        length -= chunk.bytesize
      end
      dest
    end

    def read_all(dest)
      read(@chunk_size * @chunks, dest)
    end
  end
end
