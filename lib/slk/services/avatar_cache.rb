# frozen_string_literal: true

require 'ipaddr'
require 'securerandom'
require 'socket'

module Slk
  module Services
    # Caches Slack profile avatars under <cache>/images as
    # avatar-<USER_ID>.<ext>, so a widget or a second command can reuse the
    # file instead of asking Slack again.
    # rubocop:disable Metrics/ClassLength
    class AvatarCache
      # User, bot, and workspace ids all reach users.info. Anything else is a
      # typo or a path, and has no business being joined onto a cache path.
      USER_ID_PATTERN = /\A[UWBA][A-Z0-9]{7,15}\z/

      # image_72 is a few KB and sharp enough at the size a terminal shows it.
      # The rest are fallbacks for someone whose profile only filled in one.
      IMAGE_SIZES = %w[image_72 image_48 image_192 image_32].freeze
      EXTENSIONS = %w[jpg jpeg png webp gif].freeze
      EXTENSION_BY_TYPE = {
        'image/jpeg' => 'jpg', 'image/jpg' => 'jpg', 'image/png' => 'png',
        'image/webp' => 'webp', 'image/gif' => 'gif'
      }.freeze
      MIME_BY_EXTENSION = {
        'jpg' => 'image/jpeg', 'jpeg' => 'image/jpeg', 'png' => 'image/png',
        'webp' => 'image/webp', 'gif' => 'image/gif'
      }.freeze

      SIGNATURES = {
        'image/png' => /\A\x89PNG\r\n\x1a\n/n,
        'image/jpeg' => /\A\xff\xd8\xff/n,
        'image/gif' => /\AGIF8[79]a/n,
        'image/webp' => /\ARIFF.{4}WEBP/mn
      }.freeze

      MAX_REDIRECTS = 3
      MAX_BYTES = 256 * 1024
      TIMEOUT = 10

      # An avatar is served from the public internet, so a host that resolves
      # to this machine, its LAN, or a link-local address has no business
      # being fetched. Checked on every hop, since a redirect can point
      # anywhere.
      BLOCKED_RANGES = %w[
        0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16
        172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16
        198.18.0.0/15 198.51.100.0/24 203.0.113.0/24
        224.0.0.0/4 240.0.0.0/4
        ::/96 64:ff9b::/96 64:ff9b:1::/48 100::/64 2001::/32
        fc00::/7 fe80::/10 fec0::/10 ff00::/8
      ].map { |range| IPAddr.new(range) }.freeze

      SIX_TO_FOUR = IPAddr.new('2002::/16')

      NETWORK_ERRORS = [
        SocketError,
        Errno::ECONNREFUSED,
        Errno::ETIMEDOUT,
        Net::OpenTimeout,
        Net::ReadTimeout,
        OpenSSL::SSL::SSLError
      ].freeze

      def initialize(api_client:, paths: nil, on_debug: nil)
        @api_client = api_client
        @paths = paths || Support::XdgPaths.new
        @on_debug = on_debug
        @users_apis = {}
      end

      def images_dir
        File.join(@paths.cache_dir, 'images')
      end

      # The cached file for this user, or nil. A symlink is not a cache entry:
      # whatever it points at was not written here.
      def cached_path(user_id)
        return nil unless valid_user_id?(user_id)

        EXTENSIONS.each do |ext|
          path = avatar_path(user_id, ext)
          return path if cached_file?(path)
        end
        nil
      end

      # Download the avatar for user_id unless it is already cached.
      # Returns the local path, or nil when the user has no avatar and nothing
      # is cached already. A refresh that fails keeps the copy it had.
      def fetch(workspace, user_id, refresh: false)
        entry = fetch_entry(workspace, user_id, refresh: refresh)
        entry&.first
      end

      # [path, from_cache] for the avatar, or nil. from_cache is true when the
      # path was already on disk rather than downloaded on this call, which is
      # what `slk avatar --json` reports as `cached`.
      def fetch_entry(workspace, user_id, refresh: false)
        return nil unless valid_user_id?(user_id)

        existing = cached_path(user_id)
        return [existing, true] if existing && !refresh

        url = avatar_url(workspace, user_id)
        downloaded = url && download(url)
        return [existing, true] unless downloaded

        written = write(user_id, *downloaded)
        written ? [written, false] : [existing, true]
      end

      # A cached avatar as a data: URI, which is what an HTML canvas widget
      # needs and what a terminal cannot load from a path it does not share.
      def data_uri(path, max_bytes: MAX_BYTES)
        return nil unless path && regular_file?(path)

        mime = mime_type(path)
        return nil unless mime

        bytes = File.binread(path, max_bytes + 1).to_s
        return unless bytes.bytesize <= max_bytes && SIGNATURES.fetch(mime).match?(bytes)

        "data:#{mime};base64,#{[bytes].pack('m0')}"
      rescue SystemCallError, IOError
        nil
      end

      def mime_type(path)
        MIME_BY_EXTENSION[File.extname(path).delete('.').downcase]
      end

      private

      def valid_user_id?(user_id)
        user_id.to_s.match?(USER_ID_PATTERN)
      end

      def avatar_path(user_id, ext)
        File.join(images_dir, "avatar-#{user_id}.#{ext}")
      end

      def cached_file?(path)
        stat = File.lstat(path)
        stat.file? && stat.size.positive?
      rescue SystemCallError
        false
      end

      # A symlink is never something this cache wrote, so it is not read from.
      def regular_file?(path)
        File.lstat(path).file?
      rescue SystemCallError
        false
      end

      def users_api(workspace)
        @users_apis[workspace.name] ||= Api::Users.new(@api_client, workspace, on_debug: @on_debug)
      end

      def avatar_url(workspace, user_id)
        info = users_api(workspace).info(user_id)
        profile = info.is_a?(Hash) ? info.dig('user', 'profile') : nil
        return nil unless profile.is_a?(Hash)

        IMAGE_SIZES.map { |size| profile[size].to_s.strip }.find { |url| !url.empty? }
      end

      # Returns [bytes, extension] for the first hop that answers with an
      # image, or nil. Only https is followed: the first URL comes from Slack,
      # but the last one after a redirect does not have to, so each hop is
      # checked rather than only the first. A hop whose host resolves to a
      # non-public address is refused the same way.
      def download(url, deadline: nil)
        uri = https_uri(url)

        (MAX_REDIRECTS + 1).times do
          return nil unless uri

          hop = request(uri, deadline)
          return hop[:image] if hop && hop[:image]
          return nil unless hop && hop[:redirect]

          uri = https_uri(resolve_redirect(uri, hop[:redirect]))
        end

        debug("Gave up on redirects for #{url}")
        nil
      end

      def redirect?(response)
        response.is_a?(Net::HTTPRedirection) && !response['location'].to_s.empty?
      end

      def https_uri(value)
        return nil if value.to_s.empty?

        uri = URI.parse(value.to_s)
        return uri if uri.is_a?(URI::HTTPS) && uri.host && uri.port == 443

        debug("Refusing unsafe avatar URL: #{value}")
        nil
      rescue URI::InvalidURIError
        nil
      end

      def resolve_redirect(uri, location)
        return nil if location.to_s.empty?

        URI.join(uri.to_s, location).to_s
      rescue URI::InvalidURIError
        nil
      end

      # The catch has to sit outside http.request, not inside the response
      # block: Net::HTTPResponse#reading_body runs `yield; self.body`, so a
      # throw caught inside the block would still let self.body drain the
      # rest of the response into memory. Unwinding past http.request skips
      # that read and closes the socket.
      def request(uri, deadline)
        return nil if deadline && monotonic_time >= deadline

        ip = resolve_public_ip(uri.host)
        return nil unless ip

        fetch_hop(uri, ip, deadline)
      rescue *NETWORK_ERRORS, SystemCallError => e
        debug("Failed to download avatar: #{e.message}")
        nil
      end

      def monotonic_time
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def fetch_hop(uri, ip, deadline)
        hop = nil
        catch(:abandon_download) do
          build_http_client(uri, ip, deadline).request(Net::HTTP::Get.new(uri)) do |response|
            hop = read_response(response, deadline)
          end
          hop
        end
      end

      def read_response(response, deadline)
        return { redirect: response['location'].to_s } if redirect?(response)
        return nil unless response.is_a?(Net::HTTPSuccess)

        ext = EXTENSION_BY_TYPE[content_type(response)]
        return nil unless ext

        bytes = read_body(response, deadline)
        return nil unless SIGNATURES.fetch(MIME_BY_EXTENSION.fetch(ext)).match?(bytes)

        { image: [bytes, ext] }
      end

      # Streams the body so an oversized response is abandoned rather than
      # read into memory in full. The throw is caught in #request, outside
      # http.request, so the connection closes instead of draining the rest.
      def read_body(response, deadline)
        body = String.new(encoding: Encoding::BINARY)
        response.read_body do |chunk|
          throw :abandon_download if deadline && monotonic_time >= deadline
          throw :abandon_download if body.bytesize + chunk.bytesize > MAX_BYTES

          body << chunk
        end
        body
      end

      # Resolves the host once and returns the address to connect to, so the
      # address that is validated is the address that is used: resolving again
      # inside Net::HTTP would leave a window for a rebinding answer. Only a
      # host that resolves entirely to public addresses is fetched; one private
      # answer is enough to refuse it.
      def resolve_public_ip(host)
        addresses = Addrinfo.getaddrinfo(host, nil, nil, :STREAM).map(&:ip_address)
        if addresses.empty? || !addresses.all? { |address| public_address?(address) }
          debug("Refusing to download an avatar from non-public host #{host}")
          return nil
        end

        addresses.first
      rescue SocketError, SystemCallError => e
        debug("Could not resolve avatar host #{host}: #{e.message}")
        nil
      end

      def public_address?(address)
        ip = IPAddr.new(address)
        ip = ip.native if ip.ipv4_mapped?
        # A 6to4 address carries its IPv4 gateway immediately after the prefix.
        ip = IPAddr.new((ip.to_i >> 80) & 0xffffffff, Socket::AF_INET) if SIX_TO_FOUR.include?(ip)
        BLOCKED_RANGES.none? { |range| range.family == ip.family && range.include?(ip) }
      rescue IPAddr::Error
        false
      end

      def content_type(response)
        response['Content-Type'].to_s.split(';').first.to_s.strip.downcase
      end

      def write(user_id, bytes, ext)
        path = avatar_path(user_id, ext)
        return nil unless prepare_images_dir && write_temp_file(path, bytes)

        remove_stale(user_id, ext)
        debug("Cached #{File.basename(path)} (#{bytes.bytesize} bytes)")
        path
      end

      # A temp file renamed into place, so a reader never sees a half-written
      # avatar, and created 0600 so nobody else can read it. The name is
      # random and the open is exclusive with O_NOFOLLOW, so a planted file or
      # symlink cannot redirect the write.
      def write_temp_file(path, bytes)
        publish_temp_file(temp_path(path), path, bytes)
        true
      rescue SystemCallError, IOError, EncodingError => e
        debug("Failed to cache avatar: #{e.message}")
        false
      end

      def publish_temp_file(temp, path, bytes)
        created = false
        File.open(temp, temp_file_flags, 0o600, binmode: true) do |file|
          created = true
          file.write(bytes)
        end
        File.rename(temp, path)
        created = false
      ensure
        FileUtils.rm_f(temp) if created
      end

      def temp_file_flags
        flags = File::WRONLY | File::CREAT | File::EXCL
        flags |= File::NOFOLLOW if defined?(File::NOFOLLOW)
        flags
      end

      def temp_path(path)
        "#{path}.#{Process.pid}.#{SecureRandom.hex(6)}.tmp"
      end

      def prepare_images_dir
        dir = images_dir
        return false unless safe_images_dir?(dir)

        FileUtils.mkdir_p(dir)
        return false unless safe_images_dir?(dir)

        # mkdir_p honours the umask, which can leave the directory wider than
        # the 0700 a cache of other people's faces is meant to be.
        File.chmod(0o700, dir)
        true
      rescue SystemCallError => e
        debug("Could not prepare the avatar cache directory: #{e.message}")
        false
      end

      def safe_images_dir?(dir)
        return true unless File.symlink?(dir)

        debug("Refusing to use a symlinked avatar cache directory: #{dir}")
        false
      end

      # A refreshed avatar can come back in a different format. Keeping the old
      # extension would make cached_path depend on the order it looks in.
      def remove_stale(user_id, keep_ext)
        (EXTENSIONS - [keep_ext]).each { |ext| remove_avatar(user_id, ext) }
      end

      def remove_avatar(user_id, ext)
        FileUtils.rm_f(avatar_path(user_id, ext))
      rescue SystemCallError => e
        debug("Could not remove stale avatar: #{e.message}")
      end

      # uri.host stays the connection address so TLS SNI, certificate
      # verification, and the Host header still name the host; ipaddr pins the
      # socket to the address that resolve_public_ip validated.
      def build_http_client(uri, ip, deadline)
        http = Net::HTTP.new(uri.host, uri.port)
        http.ipaddr = ip
        http.use_ssl = true
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
        http.cert_store = OpenSSL::X509::Store.new
        http.cert_store.set_default_paths
        timeout = hop_timeout(deadline)
        http.open_timeout = timeout
        http.read_timeout = timeout
        http
      end

      def hop_timeout(deadline)
        return TIMEOUT unless deadline

        remaining = deadline - monotonic_time
        throw :abandon_download unless remaining.positive?

        [remaining, TIMEOUT].min
      end

      def debug(message)
        @on_debug&.call(message)
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
