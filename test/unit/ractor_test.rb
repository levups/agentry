# frozen_string_literal: true

require "test_helper"
require "open3"

class RactorTest < Minitest::Test
  # A fresh process: prepare_for_ractors! freezes the lists the other tests change.
  def run_ruby(script)
    lib_path = File.expand_path("../../lib", __dir__)
    preamble = <<~RUBY
      require "agentry"
      Warning[:experimental] = false

      def in_ractor(*arguments, &block)
        ractor = Ractor.new(*arguments, &block)
        ractor.respond_to?(:value) ? ractor.value : ractor.take
      end
    RUBY
    Open3.capture3(RbConfig.ruby, "-I", lib_path, "-e", preamble + script)
  end

  def assert_runs(script)
    skip "#{RUBY_ENGINE} has no Ractor" unless defined?(Ractor)

    output, errors, status = run_ruby(script)

    assert status.success?, errors
    output
  end

  test "detects in a Ractor what the main one detects" do
    user_agents = Agentry.user_agents.values.flatten.uniq.map(&:to_s)

    assert_runs(<<~RUBY)
      HEADERS = Ractor.make_shareable({
        "HTTP_SEC_CH_UA" => '"Chromium";v="131", "Google Chrome";v="131", "Not_A Brand";v="24"',
        "HTTP_SEC_CH_UA_MOBILE" => "?0",
        "HTTP_SEC_CH_UA_PLATFORM" => '"Windows"',
        "HTTP_SEC_CH_UA_PLATFORM_VERSION" => '"15.0.0"',
        "HTTP_X_BOT_CATEGORY" => "Search Engine Crawler"
      })
      REQUIREMENTS = Ractor.make_shareable(
        [">= 100", "~> 17.0", "~> 1.0.a", ["> 10", "< 200"], "!", "!= 1", "abc", 9, nil, [], Gem::Version.new("60")]
      )

      def answers(user_agent)
        browser = Agentry.new(user_agent, accept_language: "fr-FR,fr;q=0.9,en;q=0.8", headers: HEADERS)
        bot = browser.bot
        [
          browser.name, browser.full_version, browser.meta, browser.accept_language.map(&:full),
          browser.platform.name, browser.platform.version, browser.device.name, browser.device.mobile?,
          bot.bot?, bot.name, bot.category, bot.search_engine?, bot.owner, bot.verified?("66.249.66.1"),
          browser.cloudflare.bot_category, Agentry::Bot.why?(user_agent)&.name,
          REQUIREMENTS.map { |requirement| browser.send(:detect_version?, browser.full_version, requirement) }
        ]
      end

      Agentry.prepare_for_ractors!
      user_agents = #{user_agents.inspect}.freeze
      expected = user_agents.map { |user_agent| answers(user_agent) }
      actual = in_ractor(user_agents) { |user_agents| user_agents.map { |user_agent| answers(user_agent) } }
      differences = user_agents.zip(expected, actual).reject { |_user_agent, main, other| main == other }
      raise "answers differ: \#{differences.first(3).inspect}" if differences.any?
    RUBY
  end

  test "asks for prepare_for_ractors! before detecting in a Ractor" do
    output = assert_runs(<<~RUBY)
      Agentry.eager_load!
      print in_ractor { Agentry.new("Mozilla/5.0") rescue $!.message }
    RUBY

    assert_equal "call Agentry.prepare_for_ractors! at boot, before detecting in a Ractor", output
  end

  test "keeps a cache in each Ractor, emptied with the main one's" do
    assert_runs(<<~RUBY)
      Agentry.prepare_for_ractors!
      cached = in_ractor do
        user_agent = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
        Agentry.new(user_agent).bot.equal?(Agentry.new(user_agent).bot)
      end
      raise "no cache in the Ractor" unless cached

      worker = Ractor.new(Ractor.current) do |main|
        Agentry.new("alice/1.0")
        main.send(Agentry::Cache.send(:tables).detection_by_user_agent.size)
        Ractor.receive
        Agentry::Cache.send(:tables).detection_by_user_agent.size
      end
      raise "kept nothing" unless Ractor.receive == 1

      Agentry.cache_size = 10
      worker.send(:cleared)
      remaining = worker.respond_to?(:value) ? worker.value : worker.take
      raise "kept \#{remaining} entries" unless remaining.zero?
    RUBY
  end

  test "freezes the lists, and keeps the main Ractor's cache" do
    assert_runs(<<~RUBY)
      Agentry.prepare_for_ractors!
      [Agentry.matchers, Agentry::Bot.matchers, Agentry::Bot.bots, Agentry::Bot.bot_exceptions].each do |list|
        raise "\#{list.class} still changes" unless list.frozen?
      end

      user_agent = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
      raise "lost the cache" unless Agentry.new(user_agent).bot.equal?(Agentry.new(user_agent).bot)

      Agentry.cache_size = 10
      raise "missed Googlebot" unless Agentry.new(user_agent).bot? && in_ractor(user_agent) { Agentry.new(_1).bot? }

      Agentry::Bot::IPRanges.load({google: ["192.0.2.0/24"]})
      raise "kept the old ranges" unless in_ractor(user_agent) { Agentry.new(_1).bot.verified?("192.0.2.1") }
    RUBY
  end
end
