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

  CACHE_TABLES = %i[@detection_by_user_agent @languages_by_header @requirement_by_string @gem_version_by_version
    @client_hints_by_key].freeze

  def read_caches_while_filling_and_emptying_them
    pattern_by_list = Agentry::Bot.instance_variable_get(:@pattern_by_list)
    user_agents = Agentry.user_agents.values
    requests = user_agents.each_with_index.map do |user_agent, index|
      headers = {"HTTP_SEC_CH_UA_PLATFORM" => %("Windows"), "HTTP_SEC_CH_UA_PLATFORM_VERSION" => %("#{index}.0.0")}
      [user_agent, "fr-FR,en;q=0.#{index}", headers, "#{index % 200}.0"]
    end
    answers = ->((user_agent, accept_language, headers, version)) do
      browser = Agentry.new(user_agent, accept_language:, headers:)
      [browser.id, browser.full_version, browser.chrome?(">= #{version}"), browser.bot?, browser.bot.search_engine?,
        browser.platform.id, browser.device.id, browser.accept_language.map(&:full),
        browser.client_hints.platform_version]
    end
    Agentry.cache_size = 0
    expected = requests.map(&answers)
    Agentry.cache_size = 8

    readers = Array.new(8) do |offset|
      Thread.new { Array.new(2) { requests.rotate(offset * 37).map(&answers).rotate(-offset * 37) } }
    end
    # Lists of their own, past the 64 kept, so that the keyword pattern table grows and empties meanwhile.
    writer = Thread.new do
      while readers.any?(&:alive?)
        65.times { |index| Agentry::Bot.keywords_pattern(["writer#{index}"]) }
        Thread.pass
      end
    end

    readers.each do |reader|
      reader.value.each { |actual| assert_equal expected, actual }
    end
    writer.join
  ensure
    [*readers, writer].compact.each(&:kill).each(&:join)
    Agentry::Bot.instance_variable_set(:@pattern_by_list, pattern_by_list)
  end

  test "reads every cache from threads that fill and empty it" do
    read_caches_while_filling_and_emptying_them
  end

  test "reads every cache from threads that fill and empty it, with the tables TruffleRuby uses" do
    locked_hash = Agentry::Cache.const_get(:LockedHash)
    table_by_name = CACHE_TABLES.to_h { |name| [name, Agentry::Cache.instance_variable_get(name)] }
    table_by_name.each_key { |name| Agentry::Cache.instance_variable_set(name, locked_hash.new) }

    read_caches_while_filling_and_emptying_them
  ensure
    table_by_name&.each { |name, table| Agentry::Cache.instance_variable_set(name, table) }
  end

  test "keeps apart user agents and headers whose bytes or encoding differ, whatever the encoding" do
    sougou = "#{Agentry["CHROME"]} éSE 2.X MetaSr 1.0"
    latin1 = sougou.encode("ISO-8859-1").b
    iso8859_14 = "#{Agentry["CHROME"]} caf\xE9".force_encoding("ISO-8859-14")
    accept_language = "fr-CH, fr;q=0.9, é"
    requests = [sougou, latin1, iso8859_14]
    answer = ->(user_agent, header) do
      agentry = Agentry.new(user_agent, accept_language: header)
      [agentry.id, agentry.accept_language.map(&:full)]
    end
    headers = [accept_language, accept_language.b, accept_language.encode("ISO-8859-1").b]

    Agentry.cache_size = 0
    expected = requests.product(headers).map { |user_agent, header| answer.call(user_agent, header) }
    Agentry.cache_size = 1000

    2.times do
      assert_equal expected, requests.product(headers).map { |user_agent, header| answer.call(user_agent, header) }
    end
    assert_equal :sougou_browser, Agentry.new(latin1).id
  end

  test "the tables TruffleRuby uses read, write and clear under their lock" do
    table = Agentry::Cache.const_get(:LockedHash).new
    lock = table.instance_variable_get(:@lock)

    [-> { table[:alice] }, -> { table[:alice] = 1 }, -> { table.clear }].each do |call|
      lock.lock
      waiter = Thread.new(&call)
      refute waiter.join(0.05), "the table did not wait for its lock"
      lock.unlock
      assert waiter.join(5)
    ensure
      lock.unlock if lock.owned?
    end
    assert_empty table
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

  test "a subclass of a built-in platform in its list accepts more than the built-in" do
    wider_linux = Class.new(Agentry::Platform::Linux) do
      def match?
        super || ua.include?("X11")
      end
    end
    matchers = Agentry::Platform.matchers.dup
    Agentry::Platform.matchers[Agentry::Platform.matchers.index(Agentry::Platform::Linux)] = wider_linux

    assert_equal :linux, Agentry::Platform.new("Mozilla/5.0 (X11; FreeBSD amd64)").id
  ensure
    Agentry::Platform.matchers.replace(matchers)
  end
end
