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
      large = emoji_data(dir, files.transform_values { 45_000 }).build(names)
      assert_equal names.first(13), large.keys
      assert_operator large.values.sum(&:bytesize), :<=, 768 * 1024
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
      assert_equal 'data:image/png;base64,eHh4', icon.build(team)
      assert_nil icon.build(team.merge('icon' => team['icon'].merge('image_default' => true)))
      File.binwrite(path, 'x' * 65_537)
      assert_nil icon.build(team)
    end
  end

  private

  def emoji_data(dir, files, aliases = {})
    FileUtils.mkdir_p(File.join(dir, 'acme'))
    files.each { |file, size| File.binwrite(File.join(dir, 'acme', file), 'x' * size) }
    map = files.to_h { |file, _| [File.basename(file, '.*'), "https://example.com/#{file}"] }
    api = Struct.new(:custom_emoji).new(map.merge(aliases))
    Slk::Services::CustomEmojiData.new(dir, 'acme', api)
  end
end
