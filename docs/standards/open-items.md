# Open items

What is known to be missing, weak or undecided. An item that needs a run (a VM, a timing or a fault test) says so. [rule-status.md](rule-status.md) says
how far the design rules are met.

## Open decisions

- Whether `filterFailMode` governs DNS too: the DNS proxy resolves normally when the service is unavailable, and ignores the setting.
- Whether the deny after an unanswered question's time limit should stay outside the fail mode.
- `DNSDomain` folds U+212A to `k` where `HostnameNormalizer` refuses it: share the `PolicyCore` rule, or pin the difference with a test.
- Rule IDs hash the `Codable` layout of `Rule`. A versioned canonical form would avoid that but orphan stored IDs, usage counters and history rows.
- Whether `PolicyCore` should return typed reason and limitation codes, with the app owning all words. It returns English sentences today, and the app
  translates limitations through a table keyed on the exact sentence.
- Whether the "Try Your Rules" page and the service-pin editor should ship.
- The app has its own registrable-domain rule beside the one in `traffic-stats`; the two differ on IP addresses.
- Require a non-empty `allowedHosts` for updates, or default to the feed host.
- Enforce the provider and lifecycle authorization tables in the listeners, or delete them. Only tests read them; each handler checks its connection itself.
- Whether to stop tracking the generated `OpenConnection.xcodeproj`.
- There is no CI: `deployment/check.py` is the local gate.
- The command line tool's text is English only.

## Not working yet

- No release has been made. The update feed address and key are empty, so there are no updates.
- The Endpoint Security extension is not wired to anything: its entitlement has to be granted by Apple.
- Downloading a blocklist from the app itself is stubbed: the service downloads the lists, and the app hides the control.
- Clustering of nearby places on the map, and the per-profile view of the DNS dashboard.

## Known limits and gaps

### Enforcement

- An allow rule for a site needs our DNS proxy: with DNS protection off, or for a program that looks names up over its own encrypted DNS, Block mode
  refuses the site. The same holds after a restart for a program that keeps an address in its own memory.
- A TCP connection without a name (macOS names one only for about 45 seconds after the lookup) is refused when every site used before at its address is
  blocked, or, when there was none, every site any program looked up there. When a site that is not blocked shares the address, it goes through. An allow
  rule covers such a connection only while its site is the one name known at the address; otherwise Block mode refuses it and Ask mode asks. A program
  with its own encrypted DNS reaches a blocked site unless another program looked it up. The service keeps these names in memory only.
- The lookups of a blocked program still leave the Mac, so it can send data inside names. macOS merges identical lookups of different programs and gives
  them one answer, so refusing one would reach programs that are allowed. For the same reason a rule for one program and a site leaves the lookup alone
  and does not see an alias (CNAME) that the site points to.
- On a network that reaches IPv4 only through NAT64, a rule for an IPv4 address or range does not match; rules for sites do.
- Where one program is allowed everything with a high priority and another looks up a blocklisted name, the allowed one can get the blocked answer from
  macOS for up to a minute.
- Block Everything makes lookups time out instead of failing at once, on purpose: nothing can tell whether a lookup that was let out would still reach the
  DNS proxy.
- macOS does not tell the filter that a program gave up while its connection was held for a question. The question stays until its limit of 29 s, and the
  answer counts from the next try on.
- An answer that came too late is a plain rule. For a program signed without a developer certificate it holds the path and identifier only, so another
  program put in its place matches it without a warning.
- On the very first start, or if the saved DNS settings cannot be read, a proxy with the service down uses cleartext system DNS until the service answers.
  Accepted, against blocking DNS.
- After the extension crashes or is killed, macOS can take up to about 70 seconds to restart the DNS proxy, and lookups fail in that gap.

### Data

- A download cut off by a server that announces no length (chunked) is reported as complete by macOS. Only the half-size rule catches it, so a smaller
  cut, a list under 100 entries and a first download are not caught.
- A list switched off or removed in the moment between the last check and the write of its new rules still gets them.
- One blocklist entry may cover an IPv4 /8 at most, but a hostile list can still name all 256. A list has to come from someone trusted.
- History is written at the service's tick, so a crash can lose about the last second of it.
- An installation with an older settings file keeps its rollback counter inside the statistics directory.
- The `version` in a request is written and not checked on purpose: during an update the app and the service differ for a moment.

### Failures that are not reported

- The legacy `hide` reply says nothing about a hide that failed.
- Endpoint Security calls ignore their results, and the path has never run with the entitlement.
- Rule origin is stored in free text (a marker in `rule.notes`, an ID prefix, a translated sentence).
- `geo-build` exits 2 for every failure and validates the month only without `--source-url`.

### Testing and tooling

- Some integration tests assert wall-clock bounds, and some test helpers still sleep for real.
- `check.py` does not line-check the Python scripts, and the `deployment` package compiles only part of the deployment sources (Xcode builds all).
- `deployment/Package.swift` builds in Swift 5 mode while Xcode builds the same files in Swift 6. `FilterPlatform` is in Swift 5 mode on purpose.
- With the menu bar item hidden, check in a real build that questions still open their window.

## Left in the views

- Some view files call platform APIs directly (save and open panels, `NSWorkspace`, `FileManager`, `MKLocalSearch`): they want ports.
- Blocklist add and update, the installed-apps scan and decoding a rules file sit inside views.
- Design tokens are missing for frame sizes, stack spacing, opacities and named colours, and `ThemeTests` does not see them.
- Large files and view bodies (`MonitorView`, `GeoMapView`, `DNSPane`, `AdvancedPane`) should be split, and duplicated components shared.
- Some counted sentences have no plural variants.
- The Map page costs memory and work while it is open, because Apple's map redraws on its own and is never unloaded. We keep Apple's map. Without a window
  the app replaces itself with a fresh copy (`RenewalPolicy`).

## Refactors

None changes behaviour.

- Contract suites for protocols with several implementations, and shared fakes in the test-support targets.
- A reason on each `try?` in production, or `do`/`catch` with a log line.
- Required ports instead of default arguments that build `SystemClock()`, `LiveFileSystem()` or a live transport.
- A written reason for every `@unchecked Sendable`.
- Split the types with more than 15 stored properties, the callables with many parameters and the "split planned" rows of [size-review.md](size-review.md).
- Remove the remaining global instances (`ServiceLog.shared`, `SecurityCodeSigning.shared` and the like).
- Typed errors in place of string errors, and one `Codable` settings document instead of `[String: Any]`.
- Capability protocols for the large interfaces (`AgentRPC`, `ConfigurationBackend`, `ServiceAPI`).
- Named constants for the remaining literals with units.
