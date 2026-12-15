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

  def test_alias_and_filters
    Dir.mktmpdir do |dir|
      files = { 'original.png' => 3, 'unused.gif' => 1, 'bad.svg' => 1, 'UP.png' => 1, 'big.gif' => 65_537 }
      data = emoji_data(dir, files, 'alias' => 'alias:original')
      assert_equal({ 'alias' => 'data:image/png;base64,eHh4' }, data.build(%w[alias bad UP big]))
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
      data = emoji_data(dir, {}, 'custom' => 'https://example.com/image') { |_| %w[gif gif] }
      assert_equal 'data:image/gif;base64,Z2lm', data.build(['custom'])['custom']
      assert_equal 'gif', File.binread(File.join(dir, 'acme/custom.gif'))
    end
  end

  def test_resize_uses_copy
    Dir.mktmpdir do |dir|
      data = emoji_data(dir, { 'large.png' => 20_000 })
      path = File.join(dir, 'acme/large.png')
      time = File.mtime(path)
      resize = lambda do |tool, flag, size, copy, **|
        assert_equal ['/usr/bin/sips', '-Z', '64'], [tool, flag, size]
        refute_equal path, copy
        assert File.binread(path) == File.binread(copy)
        File.binwrite(copy, 'xxx')
      end
      data.define_singleton_method(:system) { |*args, **opts| resize.call(*args, **opts) }
      File.stub(:executable?, true) do
        assert data.build(['large'])['large'] == 'data:image/png;base64,eHh4'
      end
      assert File.binread(path) == 'x' * 20_000
      assert_equal time, File.mtime(path)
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
        %w[xxx png]
      end
      team = { 'id' => 'T123', 'icon' => { 'image_68' => 'https://example.com/icon.png' } }
      now = Time.now
      [0, 6, 8].each do |days|
        Time.stub(:now, now + (days * 86_400)) { assert_equal 'data:image/png;base64,eHh4', icon.build(team) }
        assert_equal days < 7 ? 1 : 2, calls
      end
    end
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
      assert_equal 'data:image/png;base64,eHh4', icon.build(team)
      assert_nil icon.build(team.merge('icon' => team['icon'].merge('image_default' => true)))
      File.binwrite(path, 'x' * 65_537)
      assert_nil icon.build(team)
    end
  end

  private

  def emoji_data(dir, files, aliases = {}, &download)
    FileUtils.mkdir_p(File.join(dir, 'acme'))
    files.each { |file, size| File.binwrite(File.join(dir, 'acme', file), 'x' * size) }
    map = files.to_h { |file, _| [File.basename(file, '.*'), "https://example.com/#{file}"] }
    api = Struct.new(:custom_emoji).new(map.merge(aliases))
    data = Slk::Services::CustomEmojiData.new(dir, 'acme', api)
    downloader = data.instance_variable_get(:@downloader)
    download ||= ->(*) {}
    downloader.define_singleton_method(:download, &download)
    data
  end
end
