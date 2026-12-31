# Changelog

## [Unreleased]

## [4.2.1] — 2026-12-31

Agentry refreshes its bot lists and crawler IP ranges, speeds up IPv4 checks and fixes a hang during DNS lookups.

**Faster**
- Checking a Googlebot IPv4 address takes 7 allocations instead of 11. On Ruby 4.0.10 it took 17% less time without YJIT and 8% less with YJIT. IPv6 checks took about 3% longer with YJIT.

**Fixed**
- Turning off the DNS cache while a lookup is in progress no longer leaves the request waiting indefinitely.
- Checking an IP address in an incompatible encoding returns `false` instead of raising an exception.
- The updated lists cover 1,607 bot keywords and 3,194 IP ranges from six providers. Agentry no longer flags `Zapier` as a bot.

## [4.2.0] — 2026-12-01

Agentry now detects in Ractors, and scales with threads on JRuby.

**New**
- `Agentry.prepare_for_ractors!`, called at boot, lets any Ractor detect user agents: it builds everything like `Agentry.eager_load!`, then freezes the bot lists and matchers, which then raise `FrozenError` if changed. Each Ractor keeps its own cache, and setting `Agentry.cache_size` empties them all. Without the call, detecting in a Ractor raises `Agentry::Error` saying what to do. Nothing changes for apps that don't call it.

**Faster**
- On JRuby, reading Agentry's caches no longer takes a lock: a process answering user agents it has already seen goes from one thread's throughput to about 1.5 to 3 times it on 4 cores, instead of staying flat.

## [4.1.1] — 2026-11-29

Agentry's caches are now safe to read from parallel threads on JRuby and TruffleRuby.

**Fixed**
- On JRuby and TruffleRuby, a lookup in one of Agentry's caches no longer races another thread filling or emptying it, which could raise or miss. CRuby reads the caches exactly as before.

## [4.1.0] — 2026-11-28

New user agents are detected faster and with far fewer objects, Client Hints and version checks are parsed once, and odd input no longer raises.

**Faster**
- A user agent Agentry has not seen before is detected 11% faster: the bot list is now only searched from the bytes where a known bot name can begin.
- Checking the mobile prefixes is 14 times faster: they are grouped by first byte.
- A new user agent allocates 31 objects instead of 58: platforms and devices it cannot match are skipped without being built. An app that reopens a built-in matcher's `match?` to accept more should add a subclass to the matcher list instead.
- Client Hints are parsed once per set of headers: Windows 11 hints go from 59 to 14 objects and from about 20.7 to 8.2 µs, low-entropy hints from 27 to 7 objects.
- Version checks reuse their parsed requirement and version: `chrome?(">= 100")` goes from 22 to 5 objects and from about 3.9 to 2 µs.

**Fixed**
- Changing the bot data in place now takes effect. A bot exception replaced in place is picked up at once. A bot, search engine or category keyword renamed in place is picked up by setting `Agentry.cache_size`, in `Agentry::Bot` and its subclasses, and a `Bot` object kept across the change answers again.
- `safari?("!")` and other requirements RubyGems cannot compare answer false instead of raising. Requirements in UTF-16 or UTF-32, alone or in an Array, are read as UTF-8 instead of raising `Encoding::CompatibilityError`. A version check on a frozen browser or platform no longer raises `FrozenError`.
- A Client Hints or Cloudflare header in UTF-16 is ignored like invalid UTF-8 instead of raising `Encoding::CompatibilityError`. A Client Hints value holding a NUL byte is now ignored instead of returned.

## [4.0.0] — 2026-11-22

Agentry answers under its own name: `Agentry` instead of `Browser`, browser's names kept as deprecated aliases until 5.0.

**Breaking**
- `require "agentry"` (a bare `gem "agentry"`) no longer defines `Browser`. To keep the old names a while longer, write `gem "agentry", require: "browser"`, or keep `require: "browser/browser"`. The [migration guide](https://levups.github.io/agentry/migration.html) lists every rename and gives a prompt for a coding agent.
- Of the `browser/*` require paths, only `browser`, `browser/browser`, `browser/aliases`, `browser/testing` and `browser/rails` remain; others such as `browser/middleware` or `browser/version` raise `LoadError`.
- Class names read `Agentry::Chrome`, `Agentry::Bot`…, even where code calls them through `Browser`, and the Railtie initializer is named `"agentry"`.
- Agentry 4 refuses to load its `browser/*` paths next to the browser gem, since both define `Browser`: a bundle can't hold both until 5.0.

**New**
- `Agentry.new`, `Agentry::Bot`, `Agentry::Middleware`…, `require "agentry"`, the `agentry` helper in controllers, views and middleware blocks, and `config.agentry`.
- browser's names (`Browser`, the `browser` helper, `browser` in a middleware block, `config.browser`) still work and warn once each under `RUBYOPT=-W:deprecated`.
- `require "agentry/testing"` and `require "agentry/rails"` work on their own.

**Fixed**
- `config.agentry.default_url_options` reaches the url helpers of middleware blocks, which no longer raise when the app has no Action Mailer.

## [3.1.2] — 2026-11-22

Six more bots recognized, and fresh IP ranges for verified Google, Bing and OpenAI crawlers.

**Fixed**
- `bot?` is true for six bots added to crawler-user-agents and ai.robots.txt since 3.1.1: Claude-Agent and
  MiniMaxAgent (`ai_agent`), Google-GeminiNotebook, Haiku-SearchBot and Liner-User (`ai_assistant`), and ScooterZA
  (`monitoring_and_analytics`).
- Verified crawler IP ranges follow what their owners publish: 20 new Google ranges, 1 for Bing and 2 for OpenAI, so
  crawlers on those new addresses pass the IP check.

## [3.1.1] — 2026-11-07

Crafted request headers can no longer grow a process for good or make it raise.

**Fixed**
- Version checks no longer fill RubyGems' process-wide `Gem::Version` cache: 20,000 user agents with unique macOS
  versions grew a process by 200 MB.
- An Accept-Language header listing more than 32 languages is parsed on each request instead of cached: 1,000 such
  headers held 107 MB.
- Bytes that are not valid UTF-8 in the user agent or the Accept-Language header become U+FFFD instead of raising
  `ArgumentError`, and such client hints and Cloudflare headers are ignored.
- `Browser.new` checks the size of the user agent before reading it, so an oversized one is rejected in microseconds.

## [3.1.0] — 2026-11-06

A Google Cloud VM no longer passes as a verified Googlebot, and a forged Googlebot can no longer stall requests on reverse DNS.

**New**
- `Browser::Bot::IPRanges.dns_cache_size` caches each reverse DNS verdict per owner and IP, failures included, for `dns_cache_ttl` seconds (3,600 by default), so a forged Googlebot pays its DNS wait once per TTL instead of on every request. It is 0, off, by default.
- `dns_timeout` sets the timeout per query and per nameserver, as `Resolv` applies it. Invalid values raise `ArgumentError`.

**Fixed**
- Google's reverse DNS check accepts only `googlebot.com` and `google.com`. Any Google Cloud VM, named under `googleusercontent.com`, passed as a verified Googlebot; Google's user-triggered fetchers are covered by the IP ranges it publishes.
- The DNS timeout drops from 2 seconds to 1, and the forward lookup uses an absolute name, so the resolver never retries it under the search domains of `/etc/resolv.conf`.
- `IPRanges.refresh` and the weekly sync raise `Browser::Error` on anything implausible, and keep the current ranges: a prefix broader than /12 (IPv4) or /24 (IPv6), a private, loopback, link-local, multicast or unspecified range, a malformed document, or a redirect that leaves HTTPS or the owner's host.
- Cloudflare header values over 128 bytes are ignored.

## [3.0.0] — 2026-11-05

The gem is renamed Agentry and lives at levups/agentry; the API is untouched.

**Breaking**
- The gem is now `agentry`: replace `gem "browserx"` with `gem "agentry"` in the Gemfile (or `gem "agentry", require: "browser/browser"`). `require "browser"`, the `Browser` namespace and every predicate stay. `require "browserx"` becomes `require "agentry"`.

## [2.1.0] — 2026-11-05

The first request of each process gets cheaper: the lists ship as JSON, and `Browser.eager_load!` builds them
before a server forks.

**New**
- `Browser.eager_load!` loads the lists and builds the matchers and bot keyword tries up front, so a server that
  preloads its app before forking (Puma, Unicorn, Pitchfork) shares them with every worker. Rails calls it on its
  own when it eager loads, which production does by default. A worker's first request spent 12.9 ms building
  them, 0.2 ms once built.

**Faster**
- The lists ship as JSON: without Bootsnap's cache, a process's first request is 3× faster (12.4 → 4.0 ms with
  YJIT, 7.5 → 2.7 ms without), and `require "browser"` no longer loads Psych (32 → 21 ms with YJIT, 28 → 22 ms
  without). With Bootsnap, nothing changes. Code that used `YAML` without requiring it now needs its own
  `require "yaml"`.

## [2.0.0] — 2026-11-04

A repeated user agent is now answered in 2 µs, about 600 more bots are recognised, and bots, Cloudflare headers and
Client Hints can be checked against the request. Without the new headers, every answer stays browser 6.2.0's,
except bot detection, which finds more bots.

**Breaking**
- `bot?` is true for about 600 more user agents: bots from crawler-user-agents and ai.robots.txt, synced weekly,
  add 1,247 entries to `bots.yml`. Of the crawlers added there since 2024, browser misses 353 out of 882 and
  Agentry 11. Analytics that filter on `bot?` will count fewer humans from the day you switch.
- The Rails helper and the middleware now pass the request's headers, so Client Hints refine the answers on
  Chromium: Windows 11 is no longer `windows10?`, and Chrome for Android in desktop mode is an Android tablet,
  not a Linux desktop.

**New**
- `bot.category` (16 categories, close to Cloudflare's verified bot categories), `bot.ai?` and
  `bot.user_triggered?`. Test drivers (Playwright, Puppeteer, Selenium, headless Chrome) get the
  `browser_automation` category but are not bots, so system tests keep running as humans.
- `bot.verified?(ip)` checks a crawler against the IP ranges its owner publishes (Google, Bing, OpenAI, Apple,
  Perplexity, DuckDuckGo), shipped with the gem and refreshable at runtime; reverse DNS is opt-in. `bot.owner`
  names the owner.
- `Browser.new(ua, headers: request.env)` reads Cloudflare's bot headers (`browser.cloudflare`: verified bot,
  category, score, country; header names configurable) and Chromium's Client Hints (`browser.client_hints`,
  `platform.windows11?`).
- `Browser.cache_size` (default 1,000, `0` turns it off) bounds the new per-user-agent cache: about 1 KB per
  entry, so about 1 MB per process.

**Faster**
- Answers are cached per user agent, matchers that can't match are skipped, and bots are found through a byte
  trie. Ruby 4.0.9: a repeated user agent takes 1.8 µs instead of 57.5 with YJIT and 3.6 µs instead of 72.5
  without; 2,000 distinct user agents take 24.2 µs instead of 62.4 with YJIT and 43.9 µs instead of 77.3
  without. Objects per request: 9 instead of 116 repeated, 50 instead of 125 distinct.

**Fixed**
- Loading `browser` and `agentry` together raises a clear `LoadError` instead of one silently overriding the
  other.

## [1.0.0] — 2026-11-04

First release, forked from browser 6.2.0 (`dd88933`). Same API: `gem "agentry"` replaces
`gem "browser"` without touching a call site. Earlier versions are browser's: see its
[changelog](https://github.com/fnando/browser/blob/main/CHANGELOG.md).

**Breaking**
- Requires Ruby 3.3 or later: 3.2 reached its end of life on 2026-03-31.
- Tested against Rails 8.0 and 8.1 only: 7.0, 7.1 and 7.2 reached their end of life.

**Faster**
- Bots are detected through one prefix-trie regexp instead of one match per entry, and without detecting the
  browser twice; platform and device matchers are built lazily. A request takes 45% less time and half the
  allocations.

**Fixed**
- The railtie loads Rails, not only itself, so it works without a preloaded ActiveSupport.
- `lib/agentry.rb` exists, so Bundler's auto-require loads the gem.

**New**
- A corpus of 20,328 user agents, with snapshot and diff scripts proving answers match upstream, and a
  request benchmark.

[Unreleased]: https://github.com/levups/agentry/compare/v4.2.1...HEAD
[4.2.1]: https://github.com/levups/agentry/compare/v4.2.0...v4.2.1
[4.2.0]: https://github.com/levups/agentry/compare/v4.1.1...v4.2.0
[4.1.1]: https://github.com/levups/agentry/compare/v4.1.0...v4.1.1
[4.1.0]: https://github.com/levups/agentry/compare/v4.0.0...v4.1.0
[4.0.0]: https://github.com/levups/agentry/compare/v3.1.2...v4.0.0
[3.1.2]: https://github.com/levups/agentry/compare/v3.1.1...v3.1.2
[3.1.1]: https://github.com/levups/agentry/compare/v3.1.0...v3.1.1
[3.1.0]: https://github.com/levups/agentry/compare/v3.0.0...v3.1.0
[3.0.0]: https://github.com/levups/agentry/compare/v2.1.0...v3.0.0
[2.1.0]: https://github.com/levups/agentry/compare/v2.0.0...v2.1.0
[2.0.0]: https://github.com/levups/agentry/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/levups/agentry/releases/tag/v1.0.0
