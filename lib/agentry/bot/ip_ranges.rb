# frozen_string_literal: true

require "ipaddr"

module Agentry
  class Bot
    # The IP ranges crawler owners publish, from bot_ip_ranges.yml (rewritten
    # weekly by script/sync_ip_ranges.rb) or fetched again by `refresh`.
    module IPRanges
      GOOGLE_RANGES_URL = "https://developers.google.com/static/crawling/ipranges"
      SOURCES = {
        google: {
          keywords: %w[
            adsbot-google apis-google feedfetcher-google google-cloudvertexbot google-inspectiontool
            google-read-aloud google-safety google-site-verification googleagent-urlcontext googlebot
            googleother googleproducer mediapartners-google storebot-google
          ],
          # https://developers.google.com/search/docs/crawling-indexing/verifying-googlebot. Not
          # googleusercontent.com: a Google Cloud VM's reverse DNS is x.x.x.x.bc.googleusercontent.com, and the
          # user-triggered fetchers it also names are in the published ranges.
          domains: %w[googlebot.com google.com],
          urls: %w[common-crawlers.json special-crawlers.json user-triggered-fetchers.json
            user-triggered-fetchers-google.json user-triggered-agents.json].map { |file| "#{GOOGLE_RANGES_URL}/#{file}" }
        },
        bing: {
          keywords: %w[adidxbot bingbot bingpreview microsoftpreview msnbot],
          domains: %w[search.msn.com],
          urls: %w[https://www.bing.com/toolbox/bingbot.json]
        },
        openai: {
          keywords: %w[chatgpt-user gptbot oai-searchbot],
          domains: [],
          urls: %w[https://openai.com/gptbot.json https://openai.com/searchbot.json
            https://openai.com/chatgpt-user.json]
        },
        apple: {
          keywords: %w[applebot],
          domains: %w[applebot.apple.com],
          urls: %w[https://search.developer.apple.com/applebot.json]
        },
        perplexity: {
          keywords: %w[perplexity-user perplexitybot],
          domains: [],
          urls: %w[https://www.perplexity.ai/perplexitybot.json https://www.perplexity.ai/perplexity-user.json]
        },
        duckduckgo: {
          keywords: %w[duckassistbot duckduckbot],
          domains: [],
          urls: %w[https://duckduckgo.com/duckduckbot.json https://duckduckgo.com/duckassistbot.json]
        }
      }.freeze
      FETCH_TIMEOUT_SECONDS = 10
      # Owners move their files: Google's old URLs redirect to the new ones.
      MAX_REDIRECTS = 3
      # How long each DNS query waits for each nameserver of /etc/resolv.conf: a resolver answers in milliseconds,
      # and only a stalled one (or an attacker's own reverse zone) ever waits that long.
      DNS_TIMEOUT_SECONDS = 1
      # The broadest prefix a source may publish: a wider one, or one outside the public unicast space, is a broken
      # or compromised source, never a crawler's range.
      MIN_PREFIX_LENGTH_BY_FAMILY = {Socket::AF_INET => 12, Socket::AF_INET6 => 24}.freeze
      # Multicast and reserved: 224.0.0.0/3 (with 240.0.0.0/4 and the broadcast address), ff00::/8.
      NON_UNICAST_BY_FAMILY = {Socket::AF_INET => IPAddr.new("224.0.0.0/3"), Socket::AF_INET6 => IPAddr.new("ff00::/8")}
        .freeze

      # The owner whose crawler the lowercase user agent claims to be.
      def self.owner(ua)
        SOURCES.each_key.find do |owner|
          SOURCES[owner][:keywords].any? { |keyword| ua.include?(keyword) }
        end
      end

      # The range lookup needs only the integer. Keep IPAddr's strict dotted decimal syntax, including no leading zeros.
      IPV4_OCTET = /(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)/
      IPV4 = /\A(?:#{IPV4_OCTET}\.){3}#{IPV4_OCTET}\z/
      private_constant :IPV4_OCTET, :IPV4

      def self.include?(owner, ip)
        ip = ip.to_s
        return false unless ip.ascii_only?

        if ip.include?(":")
          address = parse(ip)
          return false unless address

          family = address.family
          number = address.to_i
        else
          return false unless IPV4.match?(ip)

          family = Socket::AF_INET
          number = ip.split(".").reduce(0) { |value, octet| (value << 8) | octet.to_i }
        end

        starts, ends = ranges_by_owner.dig(owner, family)
        return false unless starts

        index = (starts.bsearch_index { |start| start > number } || starts.size) - 1
        index >= 0 && number <= ends[index]
      end

      @dns_mutex = Mutex.new
      @dns_verdicts = {}

      class << self
        attr_reader :dns_timeout, :dns_cache_size, :dns_cache_ttl
      end

      def self.positive?(seconds)
        seconds.is_a?(Numeric) && seconds.positive?
      end

      # Seconds each DNS query waits for each nameserver.
      def self.dns_timeout=(seconds)
        raise ArgumentError, "dns_timeout must be a positive number, got #{seconds.inspect}" unless positive?(seconds)

        @dns_timeout = seconds
      end

      # How many reverse DNS verdicts to remember, the oldest dropped first: 0, the default, remembers none. A forged
      # Googlebot then costs its DNS queries once per IP and TTL, not on every request.
      def self.dns_cache_size=(size)
        unless size.is_a?(Integer) && size >= 0
          raise ArgumentError, "dns_cache_size must be an Integer >= 0, got #{size.inspect}"
        end

        @dns_cache_size = size
        clear_dns_cache
      end

      # Seconds a verdict holds, a failed lookup's as long as any other's.
      def self.dns_cache_ttl=(seconds)
        raise ArgumentError, "dns_cache_ttl must be a positive number, got #{seconds.inspect}" unless positive?(seconds)

        @dns_cache_ttl = seconds
      end

      def self.clear_dns_cache
        @dns_mutex.synchronize { @dns_verdicts.clear }
      end

      self.dns_timeout = DNS_TIMEOUT_SECONDS
      self.dns_cache_size = 0
      self.dns_cache_ttl = 3600

      # Google's documented method: the reverse lookup names one of the owner's
      # domains, and that name resolves back to the IP. Two DNS queries, or
      # none when dns_cache_size holds a fresh verdict for the IP.
      def self.verified_by_dns?(owner, ip)
        address = parse(ip)
        domains = SOURCES.dig(owner, :domains)
        return false unless address && domains&.any?
        return resolves_to?(address, domains) if dns_cache_size.zero? || !Cache.main_ractor?

        key = "#{owner} #{address}"
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        verdict, expires_at = @dns_mutex.synchronize { @dns_verdicts[key] }
        return verdict if expires_at && now < expires_at

        verdict = resolves_to?(address, domains)
        @dns_mutex.synchronize do
          # A lookup runs outside the lock. The cache may have been disabled while it was waiting.
          limit = dns_cache_size
          next if limit.zero?

          @dns_verdicts.delete(key)
          @dns_verdicts.shift while @dns_verdicts.size >= limit
          @dns_verdicts[key] = [verdict, now + dns_cache_ttl]
        end
        verdict
      end

      def self.resolves_to?(address, domains)
        require "resolv"
        Resolv::DNS.open do |dns|
          dns.timeouts = dns_timeout
          host = dns.getname(address.to_s).to_s.downcase
          domains.any? { |domain| host == domain || host.end_with?(".#{domain}") } &&
            dns.getaddresses(Resolv::DNS::Name.create("#{host}.")).any? { |resolved| IPAddr.new(resolved.to_s) == address }
        end
      rescue Resolv::ResolvError, Resolv::ResolvTimeout, SystemCallError
        false
      end

      # Prefixes ("66.249.64.0/27"), keyed by owner.
      def self.prefixes_by_owner
        @prefixes_by_owner ||= Agentry.load_data("bot_ip_ranges").transform_keys(&:to_sym)
      end

      def self.ranges_by_owner
        @ranges_by_owner ||= build_ranges(prefixes_by_owner)
      end

      # For long-lived processes: fetches every owner's ranges again and swaps
      # them in at once. Raises Agentry::Error and keeps the current ranges when
      # a source fails.
      def self.refresh
        load(fetch)
      end

      def self.load(prefixes_by_owner)
        ranges_by_owner = build_ranges(prefixes_by_owner)
        Ractor.make_shareable([prefixes_by_owner, ranges_by_owner]) if Agentry.prepared_for_ractors?
        @prefixes_by_owner = prefixes_by_owner
        @ranges_by_owner = ranges_by_owner
      end

      def self.fetch
        SOURCES.to_h do |owner, source|
          addresses = source[:urls].flat_map { |url| fetch_prefixes(url) }.map do |prefix|
            address = IPAddr.new(prefix)
            raise Error, "#{owner}: implausible prefix #{prefix.inspect}" unless plausible?(address)

            address
          rescue ArgumentError
            raise Error, "#{owner}: invalid prefix #{prefix.inspect}"
          end
          sorted = addresses.uniq.sort_by { |address| [address.family, address.to_i, address.prefix] }
          [owner, sorted.map { |address| "#{address}/#{address.prefix}" }]
        end
      end

      def self.fetch_prefixes(url)
        require "json"
        require "net/http"
        uri = URI(url)
        response = nil
        (MAX_REDIRECTS + 1).times do
          response = Net::HTTP.start(uri.host, uri.port, use_ssl: true,
            open_timeout: FETCH_TIMEOUT_SECONDS, read_timeout: FETCH_TIMEOUT_SECONDS) do |http|
            http.get(uri.request_uri, "User-Agent" => "Agentry/#{VERSION} (+https://github.com/levups/agentry)")
          end
          break unless response.is_a?(Net::HTTPRedirection)

          raise Error, "#{url}: HTTP #{response.code} without a Location" unless response["Location"]

          location = uri.merge(response["Location"])
          # Only the owner's own host, over HTTPS, publishes its ranges.
          raise Error, "#{url}: redirected to #{location}" unless location.is_a?(URI::HTTPS) && location.host == uri.host

          uri = location
        end
        raise Error, "#{url}: HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        document = JSON.parse(response.body)
        entries = document.fetch("prefixes") if document.is_a?(Hash)
        raise Error, "#{url}: no prefixes" unless entries.is_a?(Array) && entries.any?

        entries.map do |entry|
          prefix = entry["ipv4Prefix"] || entry["ipv6Prefix"] if entry.is_a?(Hash)
          raise Error, "#{url}: invalid entry #{entry.inspect[0, 100]}" unless prefix.is_a?(String)

          prefix
        end
      rescue JSON::ParserError, KeyError, URI::Error, Timeout::Error, IOError, SystemCallError, OpenSSL::SSL::SSLError => exception
        raise Error, "#{url}: #{exception.message}"
      end

      def self.plausible?(address)
        address.prefix >= MIN_PREFIX_LENGTH_BY_FAMILY.fetch(address.family) && !address.to_i.zero? &&
          !(address.private? || address.loopback? || address.link_local?) &&
          !NON_UNICAST_BY_FAMILY.fetch(address.family).include?(address)
      end

      # Per owner and address family, the merged ranges as two sorted arrays of
      # integers, first and last addresses, for a binary search.
      def self.build_ranges(prefixes_by_owner)
        prefixes_by_owner.to_h do |owner, prefixes|
          ranges_by_family = prefixes.map { |prefix| IPAddr.new(prefix) }.group_by(&:family)
          [owner.to_sym, ranges_by_family.transform_values { |addresses| merge(addresses) }]
        end
      end

      def self.merge(addresses)
        ranges = addresses.map do |address|
          range = address.to_range
          [range.begin.to_i, range.end.to_i]
        end
        ranges.sort!
        starts = []
        ends = []
        ranges.each do |first, last|
          if ends.any? && first <= ends.last + 1
            ends[-1] = last if last > ends.last
          else
            starts << first
            ends << last
          end
        end
        [starts, ends]
      end

      # A forged or malformed X-Forwarded-For must not raise in a request.
      def self.parse(ip)
        ip = ip.to_s
        return unless ip.ascii_only? && !ip.include?("/")

        address = IPAddr.new(ip)
        address.ipv4_mapped? ? address.native : address
      rescue ArgumentError
        nil
      end

      private_class_method :resolves_to?, :positive?, :fetch_prefixes, :plausible?, :build_ranges, :merge, :parse
    end
  end
end
