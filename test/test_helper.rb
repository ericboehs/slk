# frozen_string_literal: true

if ENV['COVERAGE']
  require 'simplecov'
  SimpleCov.start do
    add_filter '/test/'
    enable_coverage :branch
    minimum_coverage line: 95, branch: 95
  end
end

# Ruby block-buffers stdout when it is a pipe, as it is under CI. If the suite
# blocks rather than fails, the job is killed on timeout and everything still
# sitting in that buffer is lost — including the progress that would say where
# it stopped. Unbuffered, the log ends at the last test that finished.
$stdout.sync = true

$LOAD_PATH.unshift File.expand_path('../lib', __dir__)

require 'minitest/autorun'
require 'minitest/mock'
require 'slk'
require 'stringio'
require 'tmpdir'
require 'json'

module Slk
  module TestHelpers
    # Create a test output that captures to StringIO
    def test_output(color: false)
      io = StringIO.new
      err = StringIO.new
      Formatters::Output.new(io: io, err: err, color: color)
    end

    # Create a runner with test dependencies
    def test_runner(output: nil, config: nil, api_client: nil)
      Runner.new(
        output: output || test_output,
        config: config,
        api_client: api_client
      )
    end

    # Run a block as if the process had started under a non-UTF-8 locale, so
    # a file read that relies on Encoding.default_external fails loudly.
    def with_default_external(encoding)
      previous = Encoding.default_external
      $VERBOSE = nil # Ruby warns whenever default_external is assigned
      Encoding.default_external = encoding
      $VERBOSE = true
      yield
    ensure
      $VERBOSE = nil
      Encoding.default_external = previous
      $VERBOSE = true
    end

    # Create a temporary config directory
    def with_temp_config
      Dir.mktmpdir('slk-test') do |dir|
        old_config = ENV.fetch('XDG_CONFIG_HOME', nil)
        old_cache = ENV.fetch('XDG_CACHE_HOME', nil)
        old_appdata = ENV.fetch('APPDATA', nil)
        old_localappdata = ENV.fetch('LOCALAPPDATA', nil)

        ENV['XDG_CONFIG_HOME'] = dir
        ENV['XDG_CACHE_HOME'] = "#{dir}/cache"
        # Also set Windows env vars for cross-platform compatibility
        ENV['APPDATA'] = dir
        ENV['LOCALAPPDATA'] = "#{dir}/cache"

        yield dir
      ensure
        ENV['XDG_CONFIG_HOME'] = old_config
        ENV['XDG_CACHE_HOME'] = old_cache
        ENV['APPDATA'] = old_appdata
        ENV['LOCALAPPDATA'] = old_localappdata
      end
    end

    # Load fixture JSON
    def fixture(path)
      file = File.join(File.dirname(__FILE__), 'fixtures', path)
      JSON.parse(File.read(file))
    end

    # Mock API client that returns fixture data
    class MockApiClient
      attr_reader :calls

      def initialize
        @calls = []
        @responses = {}
      end

      def stub(method, response)
        @responses[method] = response
      end

      def post(workspace, method, params = {})
        @calls << { workspace: workspace.name, method: method, params: params }
        response = @responses[method] || { 'ok' => true }
        # A callable stub can vary its answer with the params, which is what
        # per-user endpoints need.
        response = response.call(params) if response.respond_to?(:call)
        # Stubbing an exception simulates the call failing rather than
        # returning an error payload — a network drop, a rate limit.
        raise response if response.is_a?(Exception)

        response
      end

      def get(workspace, method, params = {})
        @calls << { workspace: workspace.name, method: method, params: params }
        @responses[method] || { 'ok' => true }
      end

      def post_form(workspace, method, params = {})
        post(workspace, method, params)
      end

      def call_count
        @calls.size
      end
    end

    # Cache paths under a throwaway directory, so a test that writes the meta
    # cache cannot reach the real one in ~/.cache.
    class TempPaths
      attr_reader :dir

      def initialize(prefix = 'slk-test')
        @dir = Dir.mktmpdir(prefix)
      end

      def cache_file(name) = File.join(@dir, name)
      def ensure_cache_dir = FileUtils.mkdir_p(@dir)
    end

    # Replays scripted users.list pages with the cursor contract Slack uses:
    # each page advertises the next cursor, the last page an empty one. Tests
    # that page through a roster should exercise the real cursor-following
    # code rather than a fake that assumes it works.
    class PagedUsersClient < MockApiClient
      def initialize(pages = [])
        super()
        @pages = pages
        @index = 0
      end

      def post(workspace, method, params = {})
        return super unless method == 'users.list'

        @calls << { workspace: workspace.name, method: method, params: params }
        # Wrap around so a second scan replays the same roster, the way a
        # second call to a live API would.
        index = @index % [@pages.size, 1].max
        @index += 1
        cursor = index + 1 < @pages.size ? "cursor-#{index + 1}" : ''
        { 'ok' => true, 'members' => @pages[index] || [],
          'response_metadata' => { 'next_cursor' => cursor } }
      end
    end

    # Generate a throwaway SSH key for tests that need a real one.
    #
    # The array form is load-bearing, not style. As a shell string, `-N ''`
    # reaches cmd.exe on Windows as a literal two-character passphrase rather
    # than an empty one; ssh-keygen then prompts, and with stdin still open it
    # waits forever. That is what hung the Windows CI jobs — one orphaned
    # ssh-keygen holding a runner until GitHub's six-hour ceiling.
    #
    # Closing stdin is the belt to that braces: whatever a future ssh-keygen
    # decides to ask about, it gets EOF and fails the command instead of
    # blocking a job that then reports nothing at all.
    def create_test_ssh_key(path, type: 'ed25519', bits: nil, passphrase: '')
      args = ['ssh-keygen', '-t', type]
      args.push('-b', bits.to_s) if bits
      args.push('-f', path, '-N', passphrase, '-q')

      system(*args, in: File::NULL, out: File::NULL, err: File::NULL)
    end

    # Run a block with TZ set, for assertions that only mean anything in a
    # specific zone (DST transitions).
    #
    # Ruby on Windows reads POSIX-form TZ, not IANA names, so the assignment
    # can be silently ignored — leaving the test asserting against whatever
    # zone the machine happens to be in. Verify the switch took effect and skip
    # if it did not, rather than fail somewhere confusing.
    def with_timezone(zone, expected_offset:)
      original = ENV.fetch('TZ', nil)
      ENV['TZ'] = zone
      skip "TZ=#{zone} is not honoured on this platform" unless Time.new(2026, 1, 1).utc_offset == expected_offset

      yield
    ensure
      ENV['TZ'] = original
    end

    # America/Chicago in January: CST, six hours behind UTC.
    CHICAGO_WINTER_OFFSET = -6 * 3600

    # Mock workspace
    def mock_workspace(name = 'test', token = 'xoxb-test-token')
      Models::Workspace.new(name: name, token: token)
    end
  end
end

module Minitest
  class Test
    include Slk::TestHelpers
  end
end
