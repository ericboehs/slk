# frozen_string_literal: true

require 'test_helper'

class WidgetMediaTest < Minitest::Test
  def test_inline
    inline = Slk::Services::EmojiInliner.new
    protected_text = "`:wave:` ```a\n:wave:``` <https://example.com|:wave:> https://example.com/:wave:"
    input = ":robot: :wave::skin-tone-4: :unknown: #{protected_text}"
    assert_equal "🤖 👋🏽 :unknown: #{protected_text}", inline.replace(input)
    assert_equal ':custom:', inline.reaction('custom')
    assert_equal '👍🏻', inline.reaction('+1::skin-tone-2')
    assert_equal %w[unknown custom], inline.names.to_a
  end

  def test_theme
    theme = Slk::Services::WorkspaceTheme.new
    colors = { top_nav_bg: '#abc', column_bg: '#111', text_color: '#ffffff', badge: 'not hex' }
    assert_equal({ 'bar' => '#AABBCC', 'barText' => '#FFFFFF' },
                 theme.parse('sidebar_theme_custom_values' => colors.to_json))
    assert_nil theme.parse('sidebar_theme_custom_values' => '{"badge":"#fff"}')
    assert_equal '#4A154B', theme.parse('ia_theme' => { 'primary' => { 'palette' => 'aubergine' } })['bar']
    assert_nil theme.parse('ia_theme' => { 'primary' => { 'palette' => 'unknown' } })
  end

  PNG = "\x89PNG\r\n\x1a\n".b.freeze

  def test_cached_signatures
    Dir.mktmpdir do |dir|
      data = emoji_data(dir, {})
      images = { 'png' => PNG, 'gif' => 'GIF87a', 'jpg' => "\xff\xd8\xff".b, 'webp' => "RIFF\n123WEBP" }
      images.each do |ext, bytes|
        path = File.join(dir, "acme/custom.#{ext}")
        File.binwrite(path, bytes)
        mime = ext == 'jpg' ? 'jpeg' : ext
        assert_equal "data:image/#{mime};base64,#{[bytes].pack('m0')}", data.build(['custom'])['custom']
        File.binwrite(path, ext == 'png' ? 'GIF89a' : PNG)
        assert_empty data.build(['custom'])
        File.delete(path)
      end
    end
  end

  def test_uppercase_extension
    Dir.mktmpdir do |dir|
      data = emoji_data(dir, {}, 'custom' => 'https://example.com/image.PNG') { |_| [PNG, 'png'] }
      assert_equal ['custom'], data.build(['custom']).keys
    end
  end

  def test_alias_and_filters
    Dir.mktmpdir do |dir|
      files = { 'original.png' => 3, 'unused.gif' => 1, 'bad.svg' => 1, 'UP.png' => 1, 'big.gif' => 65_537 }
      data = emoji_data(dir, files, 'alias' => 'alias:original')
      assert_equal({ 'alias' => 'data:image/png;base64,iVBORw0KGgo=' }, data.build(%w[alias bad UP big]))
    end
  end

  def test_emoji_budgets
    Dir.mktmpdir do |dir|
      names = (1..42).map(&:to_s)
      files = names.to_h { |name| ["#{name}.gif", 1] }
      assert_equal names.first(40), emoji_data(dir, files).build(names).keys
      assert_empty emoji_data(dir, { 'large.gif' => 37_000 }).build(['large']).keys
      large = emoji_data(dir, files.transform_values { 30_000 }).build(names)
      assert_equal names.first(4), large.keys
      assert_operator large.values.sum(&:bytesize), :<=, 160 * 1024
    end
  end

  def test_download_uses_response_type
    Dir.mktmpdir do |dir|
      data = emoji_data(dir, {}, 'custom' => 'https://example.com/image') { |_| %w[GIF89a gif] }
      assert_equal 'data:image/gif;base64,R0lGODlh', data.build(['custom'])['custom']
      assert_equal 'GIF89a', File.binread(File.join(dir, 'acme/custom.gif'))
    end
  end

  def test_downloads_over_48_kb_are_not_cached
    Dir.mktmpdir do |dir|
      urls = %w[medium huge].to_h { |name| [name, "https://example.com/#{name}.png"] }
      data = emoji_data(dir, {}, urls) { |url| [PNG.ljust(url.include?('huge') ? 50_000 : 20_000), 'png'] }
      assert_equal ['medium'], data.build(urls.keys).keys
      refute_path_exists File.join(dir, 'acme/huge.png')
    end
  end

  def test_failed_downloads_count_toward_limit
    Dir.mktmpdir do |dir|
      calls = []
      urls = (1..70).to_h { |i| [i.to_s, "https://example.com/#{i}.png"] }
      data = emoji_data(dir, {}, urls) do |url|
        calls << url
        nil
      end
      assert_empty data.build(urls.keys)
      assert_equal urls.values.first(60), calls
    end
  end

  def test_deadline_stops_new_downloads_and_preserves_results
    Dir.mktmpdir do |dir|
      now = 100
      calls = []
      urls = %w[one two].to_h { |name| [name, "https://example.com/#{name}.png"] }
      data = emoji_data(dir, {}, urls) do |url|
        calls << url
        now += 10
        [PNG, 'png']
      end
      Process.stub(:clock_gettime, ->(_clock) { now }) do
        assert_equal ['one'], data.build(urls.keys).keys
      end
      assert_equal [urls['one']], calls
    end
  end

  def test_deadline_abandons_a_slow_emoji_body
    Dir.mktmpdir do |dir|
      now = 100
      chunks = 0
      response = Net::HTTPOK.new('1.1', '200', 'OK')
      response['Content-Type'] = 'image/gif'
      response.define_singleton_method(:read_body) do |&consume|
        5.times do
          chunks += 1
          now += 4
          consume.call('GIF89a')
        end
      end
      http = Struct.new(:ipaddr, :use_ssl, :verify_mode, :cert_store, :open_timeout, :read_timeout).new
      http.define_singleton_method(:request) { |_, &block| block.call(response) }
      api = Struct.new(:custom_emoji).new({ 'slow' => 'https://example.com/slow.gif' })
      data = Slk::Services::CustomEmojiData.new(dir, 'acme', api)
      data.instance_variable_get(:@downloader).define_singleton_method(:resolve_public_ip) do |_|
        now += 2
        '93.184.216.34'
      end
      Process.stub(:clock_gettime, ->(_clock) { now }) do
        Net::HTTP.stub(:new, http) { assert_empty data.build(['slow']) }
      end
      assert_equal 2, chunks
      assert_equal [8, 8], [http.open_timeout, http.read_timeout]
      assert_empty Dir.children(dir)
    end
  end

  def test_preserves_existing_emoji_directory_mode
    skip 'Windows has no Unix permission bits for File.chmod to set' if Gem.win_platform?

    Dir.mktmpdir do |dir|
      data = emoji_data(dir, {}, 'custom' => 'https://example.com/custom.png') { |_| [PNG, 'png'] }
      path = File.join(dir, 'acme')
      File.chmod(0o750, path)
      assert_equal ['custom'], data.build(['custom']).keys
      assert_equal 0o750, File.stat(path).mode & 0o777
    end
  end

  def test_http_emoji_never_reaches_downloader
    Dir.mktmpdir do |dir|
      data = emoji_data(dir, {}, 'custom' => 'http://example.com/custom.png') { |_| [PNG, 'png'] }
      assert_empty data.build(['custom'])
    end
  end

  def test_symlink_is_not_a_cached_emoji
    Dir.mktmpdir do |dir|
      data = emoji_data(dir, { 'target.png' => 8, 'fallback.gif' => 6 }, 'custom' => 'alias:fallback')
      File.symlink('target.png', File.join(dir, 'acme/custom.png'))
      assert_equal 'data:image/gif;base64,R0lGODlh', data.build(['custom'])['custom']
    end
  end

  def test_theme_ttl
    calls = 0
    api = Object.new
    api.define_singleton_method(:get_prefs) do
      calls += 1
      { 'prefs' => { 'sidebar_theme_custom_values' => { 'column_bg' => '#fff' } } }
    end
    store = Slk::Services::CacheStore.new(paths: Slk::TestHelpers::TempPaths.new)
    runner = Struct.new(:cache_store).new(store)
    runner.define_singleton_method(:users_api) { |_| api }
    theme = Slk::Services::WorkspaceTheme.new
    now = Time.now
    [0, 23, 25].each do |hours|
      Time.stub(:now, now + (hours * 3600)) { assert_equal({ 'bar' => '#FFFFFF' }, theme.fetch(runner, 'acme')) }
      assert_equal hours < 24 ? 1 : 2, calls
    end
  end

  def test_icon_ttl
    Dir.mktmpdir do |dir|
      paths = Struct.new(:cache_dir).new(dir)
      icon = Slk::Services::WorkspaceIcon.new(api_client: nil, paths: paths)
      calls = 0
      icon.define_singleton_method(:download) do |_|
        calls += 1
        [PNG, 'png']
      end
      team = { 'id' => 'T123', 'icon' => { 'image_68' => 'https://example.com/icon.png' } }
      now = Time.now
      [0, 6, 8].each do |days|
        Time.stub(:now, now + (days * 86_400)) { assert_equal 'data:image/png;base64,iVBORw0KGgo=', icon.build(team) }
        assert_equal days < 7 ? 1 : 2, calls
      end
    end
  end

  def test_invalid_domain_omits_url
    workspace = Struct.new(:name).new('acme')
    widget = Slk::Services::ThreadWidget.new(
      runner: nil, workspace: workspace, channel: 'C123', domain: 'bad/domain', media: false
    )
    widget.define_singleton_method(:resolve_conversation_label) { |*| '#general' }
    widget.define_singleton_method(:cache_store) { nil }
    Slk::Services::MetaCache.stub(:read, 'bad/domain') do
      spec = widget.document('1') { [{ 'ts' => '1', 'username' => 'Ada' }] }
      refute spec.key?(:url)
    end
  end

  def test_oversized_text_warns_once
    widget = Slk::Services::ThreadWidget.new(runner: nil, workspace: nil, channel: nil, domain: nil, media: false)
    widget.define_singleton_method(:header) { |_| {} }
    text = 'x' * (240 * 1024)
    out, err = capture_io do
      spec = widget.document('1') { [{ 'ts' => '1', 'username' => 'Ada', 'text' => text }] }
      assert_equal text, spec.dig(:messages, 0, :text)
    end
    assert_empty out
    assert_equal 1, err.lines.size
    assert_match(/warning.*240 KB/i, err)
  end

  def test_warns_when_avatar_estimate_understates_final_size
    widget = Slk::Services::ThreadWidget.new(runner: nil, workspace: nil, channel: nil, domain: nil, media: false)
    widget.define_singleton_method(:header) { |_| {} }
    widget.define_singleton_method(:trim_avatars) { |_| 0 }
    _, err = capture_io do
      widget.document('1') { [{ 'ts' => '1', 'username' => 'Ada', 'text' => 'x' * 250_000 }] }
    end
    assert_match(/warning.*240 KB/i, err)
  end

  def test_spec_budget
    widget = Slk::Services::ThreadWidget.new(runner: nil, workspace: nil, channel: nil, domain: nil)
    widget.define_singleton_method(:header) { |_| {} }
    widget.define_singleton_method(:media) { { emoji: { custom: 'x' * 40_000 }, workspaceIcon: 'x' * 40_000 } }
    widget.define_singleton_method(:avatar) { |_| 'x' * 40_000 }
    [100_000, 140_000, 220_000].each_with_index do |length, removed|
      row = { 'user' => 'U123', 'username' => 'Ada' }
      spec = widget.document('1') { [row.merge('ts' => '1', 'text' => 'x' * length), row.merge('ts' => '2')] }
      assert_operator JSON.pretty_generate(spec).bytesize, :<=, 240 * 1024
      refute spec.key?(:emoji)
      avatars = spec[:messages].map { |row| row.key?(:avatarData) }
      assert_equal ([false] * removed) + ([true] * (2 - removed)), avatars
      assert_equal removed < 2, spec.key?(:workspaceIcon)
    end
  end

  def test_icon
    Dir.mktmpdir do |dir|
      paths = Struct.new(:cache_dir).new(dir)
      icon = Slk::Services::WorkspaceIcon.new(api_client: nil, paths: paths)
      FileUtils.mkdir_p(icon.images_dir)
      path = File.join(icon.images_dir, 'team-T123.png')
      File.binwrite(path, 'xxx')
      team = { 'id' => 'T123', 'icon' => { 'image_68' => 'https://example.com/icon.png' } }
      icon.define_singleton_method(:download) { |_| nil }
      assert_nil icon.build(team)
      File.binwrite(path, PNG)
      assert_equal 'data:image/png;base64,iVBORw0KGgo=', icon.build(team)
      assert_nil icon.build(team.merge('icon' => team['icon'].merge('image_default' => true)))
      File.binwrite(path, PNG.ljust(65_537))
      assert_nil icon.build(team)
    end
  end

  private

  def emoji_data(dir, files, aliases = {}, &download)
    FileUtils.mkdir_p(File.join(dir, 'acme'))
    files.each do |file, size|
      header = file.end_with?('.png') ? PNG : 'GIF89a'
      File.binwrite(File.join(dir, 'acme', file), header.ljust(size, 'x'))
    end
    map = files.to_h { |file, _| [File.basename(file, '.*'), "https://example.com/#{file}"] }
    api = Struct.new(:custom_emoji).new(map.merge(aliases))
    data = Slk::Services::CustomEmojiData.new(dir, 'acme', api)
    downloader = data.instance_variable_get(:@downloader)
    download ||= ->(*) {}
    downloader.define_singleton_method(:download) { |url, **| download.call(url) }
    data
  end
end
