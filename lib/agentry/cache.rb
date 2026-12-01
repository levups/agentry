# frozen_string_literal: true

module Agentry
  # The detections of the last user agents, the parsed Accept-Language
  # headers, Client Hints and the versions compared, shared by the threads
  # of a process. Writes take the lock; on CRuby reads don't: under the GVL a
  # Hash read is atomic, and a thread that misses detects again. JRuby reads a
  # concurrent map, TruffleRuby a table locked on reads too.
  module Cache
    # TruffleRuby and any other Ruby but CRuby and JRuby: threads run in
    # parallel, and a Hash read racing an insert or a clear may raise or miss,
    # so reads lock each table. Only [] runs outside the writers' lock: size
    # needs no lock here.
    class LockedHash < Hash
      def initialize
        super
        @lock = Mutex.new
      end

      def [](key)
        @lock.synchronize { super }
      end

      def []=(key, value)
        @lock.synchronize { super }
      end

      def clear
        @lock.synchronize { super }
      end
    end

    # JRuby runs threads in parallel too, and has a map whose reads take no
    # lock: a lock on each read kept every thread at one thread's pace (#93).
    # Keys reach it as Ruby Strings, compared like Hash keys: JRuby would
    # otherwise convert each to a Java String, losing its encoding and bytes
    # that aren't valid, or raise for an encoding Java lacks. Keys are Strings.
    class ConcurrentTable
      RUBY_STRING = Java::OrgJruby::RubyString if RUBY_ENGINE == "jruby"

      def initialize
        @map = java.util.concurrent.ConcurrentHashMap.new
      end

      def [](key)
        @map.get(key.to_java(RUBY_STRING))
      end

      def []=(key, value)
        @map.put(key.to_java(RUBY_STRING), value)
        value
      end

      def size
        @map.size
      end

      def empty?
        @map.isEmpty
      end

      def keys
        @map.keySet.to_a
      end

      def clear
        @map.clear
      end
    end

    def self.table_class(engine)
      case engine
      when "ruby" then Hash
      when "jruby" then ConcurrentTable
      else LockedHash
      end
    end

    TABLE = table_class(RUBY_ENGINE)
    private_constant :LockedHash, :ConcurrentTable, :TABLE

    def self.table
      TABLE.new
    end

    # Far more than a browser sends. A longer list is parsed again each time: 2 KB of "a,a,a" makes a thousand
    # objects, and a thousand such headers would hold 100 MB.
    MAX_LANGUAGES_PER_CACHED_HEADER = 32
    # A browser sends a version of a few bytes: a longer one is built each time, so that the cache stays small.
    MAX_CACHED_VERSION_BYTES = 32
    # A browser names 3 brands: a forged Sec-CH-UA naming dozens is parsed each time, so that an entry stays small.
    MAX_BRANDS_PER_CACHED_HINTS = 8

    # What a cache holds can't cross Ractors: each Ractor keeps its own tables, like each process of a server.
    class Tables
      attr_reader :mutex, :detection_by_user_agent, :languages_by_header, :requirement_by_string,
        :gem_version_by_version, :client_hints_by_key, :generation

      def initialize(generation)
        @mutex = Mutex.new
        @detection_by_user_agent = Cache.send(:table)
        @languages_by_header = Cache.send(:table)
        @requirement_by_string = Cache.send(:table)
        @gem_version_by_version = Cache.send(:table)
        @client_hints_by_key = Cache.send(:table)
        @generation = generation
      end

      # The block gives the generation the tables now hold, under their lock.
      def clear
        @mutex.synchronize do
          @generation = yield
          @detection_by_user_agent.clear
          @languages_by_header.clear
          @requirement_by_string.clear
          @gem_version_by_version.clear
          @client_hints_by_key.clear
        end
      end
    end
    private_constant :Tables

    @generation = 0
    @tables = Tables.new(@generation)

    if !defined?(Ractor)
      def self.main_ractor?
        true
      end
    elsif Ractor.respond_to?(:main?)
      def self.main_ractor?
        Ractor.main?
      end
    else
      def self.main_ractor?
        Ractor.current.equal?(Ractor.main)
      end
    end

    def self.tables
      main_ractor? ? @tables : ractor_tables
    end

    # Agentry.cache_size= clears the main Ractor's tables, and moves the generation the others compare theirs with.
    def self.ractor_tables
      tables = Ractor.current[:agentry_cache_tables] ||= new_ractor_tables
      tables.clear { @generation } unless tables.generation == @generation
      tables
    end

    def self.new_ractor_tables
      raise Error, "call Agentry.prepare_for_ractors! at boot, before detecting in a Ractor" unless
        Agentry.prepared_for_ractors?

      Tables.new(@generation)
    end

    def self.cached_detection(ua)
      current_detection_by_user_agent[ua]
    end

    def self.detection(ua)
      return Detection.new(ua) if Agentry.cache_size.zero?

      tables = self.tables
      cached_detection(ua) || tables.mutex.synchronize do
        ua = -ua
        store(tables.detection_by_user_agent, ua, Detection.new(ua))
      end
    end

    # Built once: an app asks the same few requirements (">= 17") of every request, and browsers send the same few
    # versions. The block builds one; DetectVersion keeps versions out of RubyGems' own caches.
    def self.requirement(expected_version, &)
      return yield unless cacheable_version?(expected_version)

      tables = self.tables
      versioned(tables, tables.requirement_by_string, expected_version, &)
    end

    # Frozen once kept: shared by every thread, a version computes its segments once, before anyone reads it.
    def self.version(version, &)
      return yield unless cacheable_version?(version)

      tables = self.tables
      versioned(tables, tables.gem_version_by_version, version, freeze: true, &)
    end

    # Only a String of class String, keyed by its interned copy: a subclass may read itself its own way (to_str),
    # and would compare in Ruby, where another thread may grow the Hash halfway through a lookup (lock-free on CRuby).
    def self.cacheable_version?(version)
      version.instance_of?(String) && version.bytesize <= MAX_CACHED_VERSION_BYTES && Agentry.cache_size.positive?
    end

    def self.versioned(tables, value_by_version, version, freeze: false)
      version = -version
      # Built outside the lock: a malformed version raises, and other threads keep storing meanwhile.
      value_by_version[version] || begin
        value = yield
        value.freeze if freeze
        tables.mutex.synchronize { store(value_by_version, version, value) }
      end
    end

    # A copy each time: callers may change the array they get.
    def self.accept_language(header)
      return AcceptLanguage.parse(header) if Agentry.cache_size.zero?

      tables = self.tables
      languages = tables.languages_by_header[header]
      return languages.dup if languages

      languages = AcceptLanguage.parse(header)
      return languages if languages.size > MAX_LANGUAGES_PER_CACHED_HEADER

      tables.mutex.synchronize { store(tables.languages_by_header, -header, languages.freeze) }.dup
    end

    # Keyed by the hint headers, which a Chromium browser sends alike on
    # each request: ClientHints is frozen, so every request shares it.
    def self.client_hints(headers)
      values = ClientHints.header_values(headers)
      return ClientHints::NONE if values.all?(&:nil?)

      key = client_hints_key(values) if Agentry.cache_size.positive?
      tables = self.tables if key
      client_hints = key && tables.client_hints_by_key[key]
      return client_hints if client_hints

      client_hints = ClientHints.new(headers, values)
      return client_hints unless key && client_hints.brand_count <= MAX_BRANDS_PER_CACHED_HINTS

      tables.mutex.synchronize { store(tables.client_hints_by_key, key, client_hints) }
    end

    # One String made here, never the caller's: CRuby's lock-free lookup compares it in C, uninterrupted, where an
    # Array, a nil or a String subclass calls eql? in Ruby while a writer may grow the Hash. The values hold no NUL
    # byte (ClientHints.header_values), so two sets that parse apart never join alike. Values in two encodings that
    # can't join are not kept.
    def self.client_hints_key(values)
      values.join("\0")
    rescue Encoding::CompatibilityError
      nil
    end

    # Bumped when a matcher list, the bot list or its exceptions change: the
    # matchers are public arrays that apps extend at runtime, until Agentry.prepare_for_ractors! freezes them.
    def self.generation
      return @generation if lists_unchanged?

      @tables.mutex.synchronize do
        @generation += 1
        @tables.detection_by_user_agent.clear
        remember_lists
      end
      @generation
    end

    # The bot patterns first: a request between the two would cache an answer
    # from the old ones. A new generation, so that a Bot kept meanwhile answers
    # again too.
    def self.clear
      Bot.send(:rebuild_keywords)
      nil
    ensure
      @tables.clear { @generation += 1 }
    end

    # The bot list holds hundreds of entries: compared by identity and size,
    # like the Hash lists of Bot.keywords_pattern, not entry by entry on every
    # request.
    def self.lists_unchanged?
      @browser_matchers == Agentry.matchers &&
        @platform_matchers == Platform.matchers &&
        @device_matchers == Device.matchers &&
        @bot_matchers == Bot.matchers &&
        @bot_exceptions == Bot.bot_exceptions &&
        @bots.equal?(Bot.bots) && @bots_size == Bot.bots.size
    end

    def self.remember_lists
      @browser_matchers = Agentry.matchers.dup
      @platform_matchers = Platform.matchers.dup
      @device_matchers = Device.matchers.dup
      @bot_matchers = Bot.matchers.dup
      @bot_exceptions = Bot.bot_exceptions.dup
      @bots = Bot.bots
      @bots_size = Bot.bots.size
    end

    # Every Ractor compares the lists on each request: what it compares them with must be shareable too.
    def self.make_remembered_lists_shareable
      generation
      Ractor.make_shareable([@browser_matchers, @platform_matchers, @device_matchers, @bot_matchers, @bot_exceptions])
    end

    # The tables first: in a Ractor before Agentry.prepare_for_ractors!, the lists generation reads can't be.
    def self.current_detection_by_user_agent
      detection_by_user_agent = tables.detection_by_user_agent
      generation
      detection_by_user_agent
    end

    def self.store(value_by_key, key, value)
      value_by_key.clear if value_by_key.size >= Agentry.cache_size
      value_by_key[key] = value
    end

    private_class_method :table, :table_class, :lists_unchanged?, :remember_lists, :make_remembered_lists_shareable,
      :tables, :ractor_tables, :new_ractor_tables, :current_detection_by_user_agent, :client_hints_key, :versioned,
      :cacheable_version?, :store
  end
end
