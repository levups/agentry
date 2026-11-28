# frozen_string_literal: true

module Agentry
  # The detections of the last user agents, the parsed Accept-Language
  # headers, Client Hints and the versions compared, shared by the threads
  # of a process. Reads take no lock: under the GVL a Hash read is atomic,
  # and a thread that misses detects again. Writes do, for the Rubies
  # without a GVL.
  module Cache
    # Far more than a browser sends. A longer list is parsed again each time: 2 KB of "a,a,a" makes a thousand
    # objects, and a thousand such headers would hold 100 MB.
    MAX_LANGUAGES_PER_CACHED_HEADER = 32
    # A browser sends a version of a few bytes: a longer one is built each time, so that the cache stays small.
    MAX_CACHED_VERSION_BYTES = 32
    # A browser names 3 brands: a forged Sec-CH-UA naming dozens is parsed each time, so that an entry stays small.
    MAX_BRANDS_PER_CACHED_HINTS = 8

    # Extends the public lists apps change at runtime (the matchers, the bot exceptions): each list counts its own
    # changes, so that checking them costs an integer comparison per list on every request instead of comparing
    # every entry. Extended rather than subclassed, they stay Arrays (instance_of?, YAML), and a copy (dup) is a
    # plain Array again.
    module CountedList
      # Every Array method that changes its receiver: CacheTest fails when a new Ruby adds one.
      MUTATORS = %i[
        << []= append clear collect! compact! concat delete delete_at delete_if fill filter! flatten! insert keep_if
        map! pop prepend push reject! replace reverse! rotate! select! shift shuffle! slice! sort! sort_by! uniq!
        unshift
      ].freeze

      MUTATORS.each do |name|
        # Counted even when a block breaks out halfway, the list changed already; a frozen list changed nothing.
        define_method(name) do |*arguments, **options, &block|
          super(*arguments, **options, &block)
        ensure
          @list_changes += 1 unless frozen?
        end
      end

      def self.extended(list)
        list.instance_variable_set(:@list_changes, 0) unless list.frozen?
      end

      attr_reader :list_changes

      # clone keeps the module: the clone counts its own changes from there.
      private def initialize_copy(other)
        super
      ensure
        @list_changes += 1 unless frozen?
      end
    end

    @mutex = Mutex.new
    @detection_by_user_agent = {}
    @languages_by_header = {}
    @requirement_by_string = {}
    @gem_version_by_version = {}
    @client_hints_by_key = {}
    @generation = 0

    def self.cached_detection(ua)
      generation
      @detection_by_user_agent[ua]
    end

    def self.detection(ua)
      return Detection.new(ua) if Agentry.cache_size.zero?

      cached_detection(ua) || @mutex.synchronize do
        ua = -ua
        store(@detection_by_user_agent, ua, Detection.new(ua))
      end
    end

    # Built once: an app asks the same few requirements (">= 17") of every request, and browsers send the same few
    # versions. The block builds one; DetectVersion keeps versions out of RubyGems' own caches.
    def self.requirement(expected_version, &)
      versioned(@requirement_by_string, expected_version, &)
    end

    # Frozen once kept: shared by every thread, a version computes its segments once, before anyone reads it.
    def self.version(version, &)
      versioned(@gem_version_by_version, version, freeze: true, &)
    end

    # Only a String of class String, keyed by its interned copy: a subclass may read itself its own way (to_str),
    # and would compare in Ruby, where another thread may grow the Hash halfway through a lookup that takes no lock.
    def self.versioned(value_by_version, version, freeze: false)
      return yield unless version.instance_of?(String) && version.bytesize <= MAX_CACHED_VERSION_BYTES &&
        Agentry.cache_size.positive?

      version = -version
      # Built outside the lock: a malformed version raises, and other threads keep storing meanwhile.
      value_by_version[version] || begin
        value = yield
        value.freeze if freeze
        @mutex.synchronize { store(value_by_version, version, value) }
      end
    end

    # A copy each time: callers may change the array they get.
    def self.accept_language(header)
      return AcceptLanguage.parse(header) if Agentry.cache_size.zero?

      languages = @languages_by_header[header]
      return languages.dup if languages

      languages = AcceptLanguage.parse(header)
      return languages if languages.size > MAX_LANGUAGES_PER_CACHED_HEADER

      @mutex.synchronize { store(@languages_by_header, -header, languages.freeze) }.dup
    end

    # Keyed by the hint headers, which a Chromium browser sends alike on
    # each request: ClientHints is frozen, so every request shares it.
    def self.client_hints(headers)
      values = ClientHints.header_values(headers)
      return ClientHints::NONE if values.all?(&:nil?)

      key = client_hints_key(values) if Agentry.cache_size.positive?
      client_hints = key && @client_hints_by_key[key]
      return client_hints if client_hints

      client_hints = ClientHints.new(headers, values)
      return client_hints unless key && client_hints.brand_count <= MAX_BRANDS_PER_CACHED_HINTS

      @mutex.synchronize { store(@client_hints_by_key, key, client_hints) }
    end

    # One String made here, never the caller's: a lookup by it compares keys
    # in C, which no other thread interrupts, where an Array, a nil or a
    # String with a class of its own calls eql? in Ruby while a writer may grow
    # the Hash. The values hold no NUL byte (ClientHints.header_values), so
    # two sets that parse apart never join alike. Values in two encodings that
    # can't join are not kept.
    def self.client_hints_key(values)
      values.join("\0")
    rescue Encoding::CompatibilityError
      nil
    end

    # Moves when a counted list changes, when a list is replaced by another
    # object (a stub, a reset), or when the bot list grows, shrinks or is
    # replaced: a Hash keyed by keyword, compared by identity and size like
    # Bot.keywords_pattern.
    def self.generation
      return @generation if lists_unchanged?

      @mutex.synchronize do
        # Another thread may have recorded the change meanwhile.
        next @generation if lists_unchanged?

        # Read before the cache is emptied: a list changed in between is found changed by the next call.
        lists = remembered_lists
        @detection_by_user_agent.clear
        @generation += 1
        @lists = lists
        @generation
      end
    end

    def self.lists_unchanged?
      lists = @lists
      return false unless lists

      bots = Bot.bots
      bots.equal?(lists[0]) && bots.size == lists[1] &&
        in_place?(Agentry.matchers, lists[2]) && in_place?(Platform.matchers, lists[3]) &&
        in_place?(Device.matchers, lists[4]) && in_place?(Bot.matchers, lists[5]) &&
        in_place?(Bot.bot_exceptions, lists[6])
    end

    def self.remembered_lists
      bots = Bot.bots
      [bots, bots.size, *[Agentry.matchers, Platform.matchers, Device.matchers, Bot.matchers, Bot.bot_exceptions]
        .map { |list| remembered(list) }].freeze
    end

    # A counted list is remembered with its count of changes; any other Array put in its place is compared entry by
    # entry.
    def self.remembered(list)
      (list.is_a?(CountedList) ? [list, list.list_changes] : [list.dup.freeze, nil]).freeze
    end

    def self.in_place?(list, remembered)
      changes = remembered[1]
      changes ? list.equal?(remembered[0]) && list.list_changes == changes : list == remembered[0]
    end

    # The bot patterns first: a request between the two would cache an answer
    # from the old ones. A new generation, so that a Bot kept meanwhile answers
    # again too.
    def self.clear
      Bot.send(:rebuild_keywords)
      nil
    ensure
      @mutex.synchronize do
        @generation += 1
        @detection_by_user_agent.clear
        @languages_by_header.clear
        @requirement_by_string.clear
        @gem_version_by_version.clear
        @client_hints_by_key.clear
      end
    end

    def self.store(value_by_key, key, value)
      value_by_key.clear if value_by_key.size >= Agentry.cache_size
      value_by_key[key] = value
    end

    private_class_method :lists_unchanged?, :remembered_lists, :remembered, :in_place?, :client_hints_key, :versioned, :store
  end
end
