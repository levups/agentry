# frozen_string_literal: true

module Agentry
  class Bot
    GENERIC_NAME = "Generic Bot"
    AI_CATEGORIES = %i[ai_agent ai_assistant ai_crawler ai_search].freeze
    USER_TRIGGERED_CATEGORIES = %i[ai_agent ai_assistant].freeze
    # The shortest bots.yml keyword: a shorter one an app adds shortens the prefixes.
    MAX_PREFIX_BYTES = 4

    def self.matchers
      @matchers ||= default_matchers
    end

    def self.default_matchers
      DEFAULT_MATCHERS.dup
    end

    # browser's API. The gem ships its lists as JSON only: load_yaml("bots.yml")
    # reads data/bots.json.
    def self.load_yaml(path)
      json_path = Agentry.root.join("data", path.to_s.sub(/\.yml\z/, ".json"))
      return JSON.load_file(json_path) if json_path.file?

      require "yaml"
      YAML.load_file(Agentry.root.join(path))
    end

    def self.bots
      @bots ||= Agentry.load_data("bots")
    end

    def self.bot_exceptions
      @bot_exceptions ||= Agentry.load_data("bot_exceptions")
    end

    def self.search_engines
      @search_engines ||= Agentry.load_data("search_engines")
    end

    def self.category_by_keyword
      @category_by_keyword ||=
        Agentry.load_data("bot_categories").each_with_object({}) do |(category, keywords), category_by_keyword|
          keywords.each { |keyword| category_by_keyword[keyword] = category.to_sym }
        end
    end

    # Builds and Agentry.cache_size='s rebuild hold this lock, shared with the
    # subclasses, and check again under it; reads never take it: a write
    # replaces the frozen table of patterns whole, and a built trie never
    # changes. Each class keeps what it built, freed with the class.
    KEYWORDS_LOCK = Mutex.new
    # Lists an app builds on each call would pile up.
    MAX_LISTS = 64
    private_constant :KEYWORDS_LOCK, :MAX_LISTS

    # One regexp per keyword list (an Array, or a Hash keyed by keyword),
    # rebuilt when the list is replaced or changes: an Array, such as the few
    # bot exceptions, is compared entry by entry, any other list by its size,
    # and rebuild_keywords compares every list after an entry renamed in place.
    def self.keywords_pattern(keywords)
      built_from, pattern = @pattern_by_list&.[](keywords)
      return pattern if built_from && unchanged?(keywords, built_from)
      return build_keywords_pattern(keywords).last if Agentry.prepared_for_ractors?

      KEYWORDS_LOCK.synchronize do
        built_from, pattern = @pattern_by_list&.[](keywords)
        next pattern if built_from && unchanged?(keywords, built_from)

        built = build_keywords_pattern(keywords)
        pattern_by_list = (@pattern_by_list.nil? || @pattern_by_list.size >= MAX_LISTS) ?
          {}.compare_by_identity : @pattern_by_list.dup
        pattern_by_list[keywords] = built
        @pattern_by_list = pattern_by_list.freeze
        built.last
      end
    end

    # bots.yml keywords nested by byte, each end holding the keyword's rank: a
    # walk follows the few branches a byte opens, where a regexp of a thousand
    # keywords tries most of them. It starts only where the bytes read so far,
    # as one Integer, equal the start of a keyword, from the node they reach.
    def self.known_bots_trie
      list = bots
      built_list, built_from, trie = @known_bots_trie
      return trie if built_list.equal?(list) && unchanged?(list, built_from)
      return build_known_bots_trie(list).last if Agentry.prepared_for_ractors?

      KEYWORDS_LOCK.synchronize do
        built_list, built_from, trie = @known_bots_trie
        next trie if built_list.equal?(list) && unchanged?(list, built_from)

        @known_bots_trie = [list, *build_known_bots_trie(list)]
        @known_bots_trie.last
      end
    end

    def self.unchanged?(list, built_from)
      list.is_a?(Array) ? built_from == list : built_from.size == list.size
    end

    # Taken once: another thread may change the list meanwhile.
    def self.keywords_copy(list)
      (list.respond_to?(:keys) ? list.keys : list.to_a.dup).freeze
    end

    def self.build_keywords_pattern(list)
      keywords = keywords_copy(list)
      [keywords, Regexp.new(trie_source(keywords.map(&:to_s)))]
    end

    def self.build_known_bots_trie(list)
      keywords = keywords_copy(list)
      byte_lists = keywords.map { |keyword| keyword.to_s.bytes }
      prefix_bytes = byte_lists.filter_map { |bytes| bytes.size.nonzero? }.push(MAX_PREFIX_BYTES).min
      trie = {keywords:, prefix_bytes:, prefixes: {}}
      byte_lists.each_with_index do |bytes, rank|
        # An app may add an empty keyword: it never matches, the walk reads a rank one byte in.
        next if bytes.empty?

        leaf = bytes.reduce(trie) { |node, byte| node[byte] ||= {} }
        leaf[:rank] ||= rank
        head = bytes.first(prefix_bytes)
        trie[:prefixes][head.reduce(0) { |prefix, byte| (prefix << 8) | byte }] = trie.dig(*head)
      end
      [keywords, trie]
    end

    # Run by Agentry.cache_size=: rebuilds at once, in this class and its
    # subclasses, what was built from a list changed in place since, and only
    # that, so that a cache size set after Agentry.eager_load! leaves nothing
    # for the first request.
    def self.rebuild_keywords
      KEYWORDS_LOCK.synchronize { self_and_subclasses.each { |bot_class| bot_class.send(:rebuild_own_keywords) } }
    end

    def self.self_and_subclasses
      [self, *subclasses.flat_map { |subclass| subclass.send(:self_and_subclasses) }]
    end

    def self.rebuild_own_keywords
      if @pattern_by_list
        pattern_by_list = {}.compare_by_identity
        @pattern_by_list.each do |list, built|
          pattern_by_list[list] = (keywords_copy(list) == built.first) ? built : build_keywords_pattern(list)
        end
        @pattern_by_list = pattern_by_list.freeze
      end
      list, keywords, = @known_bots_trie
      @known_bots_trie = [list, *build_known_bots_trie(list)] if list && keywords_copy(list) != keywords
    end

    # Frozen by Agentry.prepare_for_ractors!, so that every Ractor reads what was built: a list built later, which
    # Ractors can't share, is built on each call.
    def self.make_keywords_shareable
      self_and_subclasses.each { |bot_class| bot_class.send(:make_own_keywords_shareable) }
    end

    def self.make_own_keywords_shareable
      Ractor.make_shareable(@pattern_by_list)
      Ractor.make_shareable(@known_bots_trie)
    end

    private_class_method :unchanged?, :keywords_copy, :build_keywords_pattern, :build_known_bots_trie,
      :rebuild_keywords, :self_and_subclasses, :rebuild_own_keywords, :make_keywords_shareable,
      :make_own_keywords_shareable

    # The rank of a bots.yml keyword the user agent holds: the lowest, or the
    # first one found when `lowest: false`.
    def self.known_bot_rank(ua, lowest: true, trie: known_bots_trie)
      prefixes = trie[:prefixes]
      prefix_bytes = trie[:prefix_bytes]
      mask = (1 << (8 * prefix_bytes)) - 1
      prefix = 0
      found = nil
      ua.bytesize.times do |index|
        prefix = ((prefix << 8) | ua.getbyte(index)) & mask
        next unless index + 1 >= prefix_bytes && (node = prefixes[prefix])

        position = index + 1
        while node
          rank = node[:rank]
          if rank
            return rank unless lowest

            found = rank if found.nil? || rank < found
          end
          node = node[ua.getbyte(position)]
          position += 1
        end
      end
      found
    end

    # A Regexp.union of hundreds of words tries each of them at every
    # position; nested by common prefix, the regexp follows a single branch
    # per character.
    def self.trie_source(words)
      trie = {}
      words.each do |word|
        leaf = word.each_char.reduce(trie) { |node, char| node[char] ||= {} }
        leaf[:end] = true
      end
      trie_node_source(trie) || "(?!)"
    end

    def self.trie_node_source(node)
      # A shorter keyword matches wherever a longer one would.
      return "" if node.key?(:end)

      branches = node.map do |char, child|
        Regexp.escape(char) + trie_node_source(child)
      end
      (branches.size == 1) ? branches.first : "(?:#{branches.join("|")})"
    end
    private_class_method :trie_source, :trie_node_source

    def self.why?(ua)
      ua = ua.scrub unless ua.valid_encoding?
      ua = ua.downcase.strip
      browser = Agentry.new(ua)
      matchers.find { |matcher| matcher.call(ua, browser) }
    end

    attr_reader :ua

    def initialize(ua)
      @ua = ua.downcase.strip
    end

    # A bot is shared by the browsers of its user agent: each answer holds
    # until a matcher list or the bot list changes.
    def bot?
      generation = Cache.generation
      unless @bot&.first == generation
        @bot = [generation, !bot_exception? && detect_bot?]
      end
      @bot.last
    end

    def why?
      self.class.matchers.find { |matcher| matcher.call(ua, self) }
    end

    def search_engine?
      ua.match?(self.class.keywords_pattern(self.class.search_engines))
    end

    def name
      return unless bot?

      generation = Cache.generation
      unless @name&.first == generation
        @name = [generation, self.class.bots[known_bot_keyword] || GENERIC_NAME]
      end
      @name.last
    end

    # Test drivers have a category, but no bot? (bot_categories.yml).
    def category
      return if bot_exception?

      keyword = bot? && known_bot_keyword
      keyword ||= ua[self.class.keywords_pattern(self.class.category_by_keyword)]
      self.class.category_by_keyword[keyword]
    end

    def ai?
      AI_CATEGORIES.include?(category)
    end

    def user_triggered?
      USER_TRIGGERED_CATEGORIES.include?(category)
    end

    # The owner publishing the IP ranges of the crawler this user agent claims
    # to be (:google, :bing, :openai, :apple, :perplexity, :duckduckgo).
    def owner
      return unless bot?

      @owner = IPRanges.owner(ua) unless defined?(@owner)
      @owner
    end

    # Whether the IP belongs to the owner's published ranges. reverse_dns: true
    # also asks the DNS for an IP outside them (Google, Bing and Apple): two
    # network queries.
    def verified?(ip, reverse_dns: false)
      return false unless owner

      IPRanges.include?(owner, ip) || (reverse_dns && IPRanges.verified_by_dns?(owner, ip))
    end

    # The rank and its keyword from the same trie: another thread may rebuild it meanwhile.
    private def known_bot_keyword
      trie = self.class.known_bots_trie
      rank = self.class.known_bot_rank(ua, trie:)
      trie[:keywords][rank] if rank
    end

    private def bot_exception?
      ua.match?(self.class.keywords_pattern(self.class.bot_exceptions))
    end

    private def detect_bot?
      self.class.matchers.any? do |matcher|
        matcher.call(ua, default_matchers.include?(matcher) ? nil : browser)
      end
    end

    # The built-in matchers ignore the browser: building it would detect the
    # user agent twice.
    private def default_matchers
      DEFAULT_MATCHERS
    end

    private def browser
      @browser ||= Agentry.new(ua)
    end

    private :ua
  end
end
