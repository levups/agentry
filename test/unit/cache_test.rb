# frozen_string_literal: true

require "test_helper"

class CacheTest < Minitest::Test
  class CustomBrowser < Agentry::Base
    def id
      :custom
    end

    def match?
      ua.include?("Custom")
    end
  end

  class CustomPlatform < Agentry::Platform::Base
    def id
      :custom
    end

    def match?
      ua.include?("Custom")
    end
  end

  class CustomDevice < Agentry::Device::Base
    def id
      :custom
    end

    def match?
      ua.include?("Custom")
    end
  end

  setup do
    Agentry.cache_size = 1000
  end

  teardown do
    Agentry.cache_size = 1000
  end

  def cached_user_agents
    Agentry::Cache.instance_variable_get(:@detection_by_user_agent).keys
  end

  test "shares the detection of a user agent between its browsers" do
    first = Agentry.new(Agentry["CHROME"])
    second = Agentry.new(Agentry["CHROME"])

    refute_same first, second
    assert_same first.platform, second.platform
    assert_same first.device, second.device
    assert_same first.bot, second.bot
  end

  test "keeps the caller's user agent and accept language per browser" do
    user_agent = Agentry["CHROME"].dup
    browser = Agentry.new(user_agent, accept_language: "fr")
    other = Agentry.new(Agentry["CHROME"], accept_language: "en")

    assert_same user_agent, browser.ua
    assert_equal "fr", browser.accept_language.first.code
    assert_equal "en", other.accept_language.first.code
  end

  test "keys the cache on a frozen copy of the user agent" do
    user_agent = Agentry["CHROME"].dup
    Agentry.new(user_agent).platform
    user_agent.replace(Agentry["FIREFOX"])

    assert Agentry.new(Agentry["CHROME"]).chrome?
    assert Agentry.new(Agentry["CHROME"]).platform.mac?
    assert Agentry.new(user_agent).firefox?
  end

  test "detects again when cache_size is 0" do
    Agentry.cache_size = 0
    first = Agentry.new(Agentry["CHROME"])
    second = Agentry.new(Agentry["CHROME"])

    assert second.chrome?
    refute_same first.platform, second.platform
    assert_empty cached_user_agents
  end

  test "empties the cache when full" do
    Agentry.cache_size = 2
    %w[CHROME FIREFOX SAFARI].each { |key| Agentry.new(Agentry[key]) }

    assert_equal [Agentry["SAFARI"]], cached_user_agents
  end

  test "rejects a cache_size that is not a positive Integer or 0" do
    assert_raises(ArgumentError) { Agentry.cache_size = -1 }
    assert_raises(ArgumentError) { Agentry.cache_size = nil }
  end

  test "raises on an oversized user agent before caching it" do
    user_agent = "x" * Agentry.user_agent_size_limit
    Agentry::Cache.clear

    assert_raises(Agentry::Error) { Agentry.new(user_agent) }
    assert_empty cached_user_agents
  end

  test "raises on a cached user agent once the size limit is lowered" do
    Agentry.new(Agentry["CHROME"])
    limit = Agentry.user_agent_size_limit
    Agentry.user_agent_size_limit = 10

    assert_raises(Agentry::Error) { Agentry.new(Agentry["CHROME"]) }
  ensure
    Agentry.user_agent_size_limit = limit
  end

  test "detects again when a browser matcher is added" do
    refute_equal :custom, Agentry.new("Custom").id

    Agentry.matchers.unshift(CustomBrowser)
    assert_equal :custom, Agentry.new("Custom").id
  ensure
    Agentry.matchers.delete(CustomBrowser)
    assert_equal :unknown_browser, Agentry.new("Custom").id
  end

  test "detects again when a platform matcher is added" do
    refute_equal :custom, Agentry.new("Custom").platform.id

    Agentry::Platform.matchers.unshift(CustomPlatform)
    assert_equal :custom, Agentry.new("Custom").platform.id
  ensure
    Agentry::Platform.matchers.delete(CustomPlatform)
  end

  test "a browser of a cached user agent answers again when a platform matcher is added" do
    Agentry.new("Custom").platform.id
    browser = Agentry.new("Custom")

    Agentry::Platform.matchers.unshift(CustomPlatform)
    assert_equal :custom, browser.platform.id
  ensure
    Agentry::Platform.matchers.delete(CustomPlatform)
  end

  test "detects again when a device matcher is replaced" do
    refute_equal :custom, Agentry.new("Custom").device.id
    unknown_device = Agentry::Device.matchers.last

    Agentry::Device.matchers[-1] = CustomDevice
    assert_equal :custom, Agentry.new("Custom").device.id
  ensure
    Agentry::Device.matchers[-1] = unknown_device
  end

  test "answers again when a bot matcher is added" do
    browser = Agentry.new("cached-script")
    refute browser.bot?

    matcher = ->(ua, _browser) { ua.include?("cached-script") }
    Agentry::Bot.matchers << matcher
    assert browser.bot?
    assert Agentry.new("cached-script").bot?
    assert_equal "Generic Bot", Agentry.new("cached-script").bot.name
  ensure
    Agentry::Bot.matchers.delete(matcher)
  end

  test "names again when the bot list grows" do
    assert_equal "Generic Bot", Agentry.new("cachedbot/1.0").bot.name

    Agentry::Bot.bots["cachedbot"] = "Cached Bot"
    assert_equal "Cached Bot", Agentry.new("cachedbot/1.0").bot.name
  ensure
    Agentry::Bot.bots.delete("cachedbot")
  end

  test "names a bot by a keyword shorter than the bots.yml ones" do
    refute Agentry.new("Mozilla/5.0 qz/1.0").bot?

    Agentry::Bot.bots["qz/"] = "QZ"
    assert_equal "QZ", Agentry.new("Mozilla/5.0 qz/1.0").bot.name
    assert_equal "QZ", Agentry.new("qz/1.0").bot.name
  ensure
    Agentry::Bot.bots.delete("qz/")
  end

  test "answers again when a bot exception is added" do
    assert Agentry.new("cachedbot/1.0").bot?

    Agentry::Bot.bot_exceptions << "cachedbot"
    refute Agentry.new("cachedbot/1.0").bot?
  ensure
    Agentry::Bot.bot_exceptions.delete("cachedbot")
  end

  ARRAY_READERS = %i[
    & * + - <=> == [] all? any? assoc at bsearch bsearch_index collect combination compact count cycle deconstruct
    detect difference dig drop drop_while each each_index empty? eql? fetch fetch_values filter find find_index first
    flatten freeze hash include? index inspect intersect? intersection join last length map max min minmax none? one?
    pack permutation product rassoc reject repeated_combination repeated_permutation reverse reverse_each rfind rindex
    rotate sample select shuffle size slice sort sum take take_while to_a to_ary to_h to_s transpose union uniq
    values_at zip |
  ].freeze
  # What other Rubies add to Array, each checked to leave the array as it was. JRuby: copy_data and
  # copy_data_simple copy it into a Java array, dimensions reads its nesting, nitems counts its non-nil entries,
  # each_slice and resolve_feature_path read it. A method another Ruby adds that changes an array belongs in
  # Cache::CountedList::MUTATORS instead, or a change through it would leave cached answers stale.
  ENGINE_ARRAY_READERS = {
    "jruby" => %i[copy_data copy_data_simple dimensions each_slice nitems resolve_feature_path]
  }.freeze

  # Ruby's own methods, read in a process without Active Support: its additions change an array through them.
  test "knows which Array methods change a list" do
    ruby_methods = IO.popen([RbConfig.ruby, "-e", "puts Array.public_instance_methods(false)"], &:readlines)
      .map { |method| method.chomp.to_sym }

    assert_predicate $?, :success?
    assert_includes ruby_methods, :push
    assert_empty ruby_methods - Agentry::Cache::CountedList::MUTATORS - ARRAY_READERS -
      ENGINE_ARRAY_READERS.fetch(RUBY_ENGINE, [])
  end

  test "answers again when a list is replaced by another array" do
    browser_matchers = Agentry.matchers
    refute_equal :custom, Agentry.new("Custom").id

    Agentry.instance_variable_set(:@matchers, [CustomBrowser, *browser_matchers])
    assert_equal :custom, Agentry.new("Custom").id
    Agentry.matchers.shift
    refute_equal :custom, Agentry.new("Custom").id
  ensure
    Agentry.instance_variable_set(:@matchers, browser_matchers)
  end

  test "answers again when a block stops a change halfway" do
    assert Agentry.new("cachedbot/1.0").bot?
    Agentry::Bot.bot_exceptions.push("cachedbot", "stop-here")
    refute Agentry.new("cachedbot/1.0").bot?

    Agentry::Bot.bot_exceptions.delete_if do |exception|
      break if exception == "stop-here"

      exception == "cachedbot"
    end
    assert Agentry.new("cachedbot/1.0").bot?
  ensure
    Agentry::Bot.bot_exceptions.delete("cachedbot")
    Agentry::Bot.bot_exceptions.delete("stop-here")
  end

  test "changes a list from a signal handler" do
    matcher = ->(ua, _browser) { ua.include?("trapped-script") }
    refute Agentry.new("trapped-script").bot?

    handled = Queue.new
    previous_handler = Signal.trap("USR2") do
      Agentry::Bot.matchers << matcher
      handled << true
    end
    Process.kill("USR2", Process.pid)
    assert handled.pop(timeout: 10), "the signal was not handled"
    assert Agentry.new("trapped-script").bot?
  ensure
    # Never DEFAULT while the signal may still be pending: it would end the test process.
    Signal.trap("USR2", previous_handler || "IGNORE")
    Agentry::Bot.matchers.delete(matcher)
  end

  test "builds a frozen browser of an app's class again for a cached user agent" do
    frozen_browser = Class.new(CustomBrowser) do
      def initialize(...)
        super
        freeze
      end
    end
    Agentry.matchers.unshift(frozen_browser)

    2.times { assert_predicate Agentry.new("Custom"), :frozen? }
  ensure
    Agentry.matchers.delete(frozen_browser)
  end

  test "detects again after each change to a list" do
    exceptions = Agentry::Bot.bot_exceptions.dup
    arguments_by_method = {
      :<< => ["x"], :[]= => [0, "x"], :append => ["x"], :concat => [["x"]], :delete => ["x"], :delete_at => [0],
      :fill => [0], :insert => [0, "x"], :prepend => ["x"], :push => ["x"], :replace => [["x"]], :unshift => ["x"],
      :slice! => [0]
    }

    Agentry::Cache::CountedList::MUTATORS.each do |method|
      Agentry.new(Agentry["CHROME"])
      Agentry::Bot.bot_exceptions.public_send(method, *arguments_by_method[method]) { 0 }

      assert_nil Agentry::Cache.cached_detection(Agentry["CHROME"]), method
      Agentry::Bot.bot_exceptions.replace(exceptions)
    end
  ensure
    Agentry::Bot.bot_exceptions.replace(exceptions)
  end

  test "keeps the public lists Arrays, and their copies plain Arrays" do
    assert_instance_of Array, Agentry::Bot.bot_exceptions
    assert_equal Agentry::Bot.bot_exceptions, YAML.safe_load(Agentry::Bot.bot_exceptions.to_yaml)
    copy = Agentry::Platform.matchers.dup
    Agentry.new(Agentry["CHROME"])

    copy << CustomPlatform
    refute_nil Agentry::Cache.cached_detection(Agentry["CHROME"])
  end

  test "counts no change to a frozen list" do
    matchers = Agentry::Bot.matchers
    Agentry::Bot.instance_variable_set(:@matchers, matchers.dup.extend(Agentry::Cache::CountedList).freeze)
    Agentry.new(Agentry["CHROME"])

    assert_raises(FrozenError) { Agentry::Bot.matchers << ->(*) { false } }
    refute_nil Agentry::Cache.cached_detection(Agentry["CHROME"])
  ensure
    Agentry::Bot.instance_variable_set(:@matchers, matchers)
  end

  test "answers again when a bot exception is replaced in place" do
    exception = Agentry::Bot.bot_exceptions.first
    assert Agentry.new("cachedbot/1.0").bot?

    Agentry::Bot.bot_exceptions[0] = "cachedbot"
    refute Agentry.new("cachedbot/1.0").bot?
  ensure
    Agentry::Bot.bot_exceptions[0] = exception
  end

  test "finds a search engine renamed in place once the cache size is set" do
    search_engines = Agentry::Bot.search_engines.dup
    refute Agentry::Bot.new("renamedengine/1.0").search_engine?

    Agentry::Bot.search_engines.delete(search_engines.keys.first)
    Agentry::Bot.search_engines["renamedengine"] = "Renamed Engine"
    Agentry.cache_size = 1000
    assert Agentry::Bot.new("renamedengine/1.0").search_engine?
  ensure
    Agentry::Bot.search_engines.replace(search_engines)
  end

  test "names a bot renamed in place once the cache size is set, as the README says" do
    bots = Agentry::Bot.bots.dup
    refute Agentry.new("Mozilla/5.0 renamedfoo/1.0").bot?

    Agentry::Bot.bots.delete(bots.keys.first)
    Agentry::Bot.bots["renamedfoo"] = "Renamed Foo"
    Agentry.cache_size = 1000
    assert_equal "Renamed Foo", Agentry.new("Mozilla/5.0 renamedfoo/1.0").bot.name
  ensure
    Agentry::Bot.bots.replace(bots)
  end

  test "a bot kept across a rename answers again once the cache size is set" do
    bots = Agentry::Bot.bots.dup
    bot = Agentry::Bot.new("Mozilla/5.0 renamedfoo/1.0")
    refute bot.bot?

    Agentry::Bot.bots.delete(bots.keys.first)
    Agentry::Bot.bots["renamedfoo"] = "Renamed Foo"
    Agentry.cache_size = 1000
    assert_equal "Renamed Foo", bot.name
  ensure
    Agentry::Bot.bots.replace(bots)
  end

  # The request copies the list, then waits inside trie_source while the app renames an engine and sets the cache
  # size: the rebuild must not be overwritten by the request's older pattern.
  test "finds a search engine renamed while a request builds the old pattern" do
    search_engines = Agentry::Bot.search_engines.dup
    trie_source = Agentry::Bot.method(:trie_source)
    building = Queue.new
    resume = Queue.new
    Agentry::Bot.define_singleton_method(:trie_source) do |words|
      if Thread.current[:slow_build]
        building << true
        resume.pop
      end
      trie_source.call(words)
    end

    Agentry::Bot.search_engines["growingengine"] = "Growing Engine"
    request = Thread.new do
      Thread.current[:slow_build] = true
      Agentry::Bot.new("x").search_engine?
    end
    assert building.pop(timeout: 10), "the request did not build the pattern"
    Agentry::Bot.search_engines.delete(search_engines.keys.first)
    Agentry::Bot.search_engines["renamedengine"] = "Renamed Engine"
    rebuild = Thread.new { Agentry.cache_size = 1000 }
    Thread.pass until rebuild.stop? || !rebuild.alive?
    resume << true
    [request, rebuild].each { |thread| assert thread.join(10) }

    assert Agentry::Bot.new("renamedengine/1.0").search_engine?
  ensure
    # Never leave a thread holding the lock behind: teardown sets the cache size.
    resume << true
    [request, rebuild].compact.each { |thread| thread.join(10) }
    Agentry::Bot.define_singleton_method(:trie_source, trie_source)
    Agentry::Bot.singleton_class.send(:private, :trie_source)
    Agentry::Bot.search_engines.replace(search_engines)
  end

  test "a subclass of Bot finds bots and search engines" do
    subclass = Class.new(Agentry::Bot)
    bot = subclass.new("Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)")

    assert bot.bot?
    assert bot.search_engine?
    assert_equal "Google Bot", bot.name
  end

  test "a subclass of Bot names a bot renamed in place once the cache size is set" do
    bots = Agentry::Bot.bots.dup
    subclass = Class.new(Agentry::Bot) do
      def self.bots
        Agentry::Bot.bots
      end
    end
    assert_equal "Google Bot", subclass.new("Googlebot/2.1").name

    Agentry::Bot.bots.delete(bots.keys.first)
    Agentry::Bot.bots["renamedfoo"] = "Renamed Foo"
    Agentry.cache_size = 1000
    assert_equal "Renamed Foo", subclass.new("Mozilla/5.0 renamedfoo/1.0").name
  ensure
    Agentry::Bot.bots.replace(bots)
  end

  test "names a bot from a bot list that is not a Hash" do
    table = Agentry::Bot.bots.to_a.to_h
    list = Object.new
    list.define_singleton_method(:keys) { table.keys }
    list.define_singleton_method(:[]) { |keyword| table[keyword] }
    list.define_singleton_method(:size) { table.size }
    subclass = Class.new(Agentry::Bot)
    subclass.define_singleton_method(:bots) { list }

    assert_equal "Google Bot", subclass.new("Mozilla/5.0 (compatible; Googlebot/2.1)").name
  end

  test "compares versions alike with the cache on and off" do
    chrome_user_agent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) " \
      "Chrome/142.0.0.0 Safari/537.36"
    long_version = "1#{".0" * 40}"
    answers = lambda do
      browser = Agentry.new(chrome_user_agent.sub("142.0.0.0", long_version))
      chrome = Agentry.new(chrome_user_agent)
      [chrome.chrome?(">= 10"), chrome.chrome?("< 10"), chrome.chrome?([">= 1", "< 1000"]), chrome.chrome?(Integer(chrome.version)),
        chrome.chrome?("not a version"), browser.chrome?("~> 1.0"), browser.chrome?(">= 2")]
    end
    cached = Array.new(2) { answers.call }
    Agentry.cache_size = 0

    assert_equal [[true, false, true, true, false, true, false]] * 3, cached + [answers.call]
  end

  test "compares a requirement given as a String subclass" do
    requirement = Class.new(String).new(">= 1")
    chrome = Agentry.new(Agentry["CHROME"])

    2.times { assert chrome.chrome?(requirement) }
  end

  test "parses an accept language once and hands out copies" do
    first = Agentry.new("", accept_language: "fr-FR,en;q=0.8").accept_language
    first.clear
    second = Agentry.new("", accept_language: "fr-FR,en;q=0.8").accept_language

    assert_equal %w[fr-FR en], second.map(&:full)
    assert_same second.first,
      Agentry.new("", accept_language: "fr-FR,en;q=0.8").accept_language.first
  end

  test "does not cache an accept language listing more languages than a browser sends" do
    header = Array.new(Agentry::Cache::MAX_LANGUAGES_PER_CACHED_HEADER + 1) { |index| "x#{index}" }.join(",")
    Agentry::Cache.clear

    languages = Agentry.new("", accept_language: header).accept_language

    assert_equal %w[x0 x1], languages.first(2).map(&:full)
    assert_empty Agentry::Cache.instance_variable_get(:@languages_by_header)
    Agentry.new("", accept_language: header.sub(/,x\d+\z/, "")).accept_language
    assert_equal 1, Agentry::Cache.instance_variable_get(:@languages_by_header).size
  end

  test "gives the same answers from concurrent threads" do
    user_agents = Agentry.user_agents.values
    answers = ->(browser) do
      [browser.id, browser.full_version, browser.bot?, browser.bot.name,
        browser.platform.id, browser.device.id, browser.device.mobile?]
    end
    Agentry.cache_size = 0
    expected = user_agents.map { |user_agent| answers.call(Agentry.new(user_agent)) }
    Agentry.cache_size = 50

    threads = Array.new(4) do
      Thread.new do
        Array.new(3) do
          user_agents.map { |user_agent| answers.call(Agentry.new(user_agent)) }
        end
      end
    end

    threads.each do |thread|
      thread.value.each { |actual| assert_equal expected, actual }
    end
  end

  test "skips a browser, platform or device only when its match? could not be true" do
    corpus = File.foreach(Agentry.root.join("corpus/user_agents.txt"),
      chomp: true)
    user_agents = Agentry.user_agents.values + corpus.to_a
    required_patterns = [Agentry, Agentry::Platform, Agentry::Device]
      .flat_map { |detector| detector.const_get(:REQUIRED_PATTERN_BY_MATCHER).to_a }

    required_patterns.each do |matcher_class, pattern|
      user_agents.each do |user_agent|
        next if user_agent.bytesize >= Agentry.user_agent_size_limit
        next unless matcher_class.new(user_agent).match?

        assert_match pattern, user_agent, matcher_class.name
      end
    end
  end
end
