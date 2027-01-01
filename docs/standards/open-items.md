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

- Release 0.1.0 is out through GitHub and Homebrew. The update feed address and key of the built-in updater are empty, so updates come only through Homebrew.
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
- A rule by signature holds a program only while the filter can check it against the running program. When that fails later, for example for an app
  that runs on while its file is replaced, a rule by signature alone does not match until the app starts again, and the mode decides. This is so for
  rules made by hand, for an older Block from a question, and for Allow, where the person is asked again. Block names the program by path as well
 ; pressing Block again adds the path to an older one.
- The Wi-Fi login page behind an encrypted system resolver (a configuration profile) has not been tried on a real login network. Before the login the
  network's own servers are asked for the login names, unencrypted. The tests cover the routing, not the reading of those servers from the settings
  macOS keeps (`DNSProxySystemResolvers.ofNetwork`). Needs a run in the test VM with such a profile and a network that has a login page.
- While protection is off or paused, the filter is told to let connections through when the service is away, and keeps that on disk. When the service is
  away at the very moment a pause ends, connections go through until it is back, also with "Block the connection" chosen for that case and in Block
  mode. The filter would have to know when the pause ends.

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

## Left from the bug hunt

Added 1 January 2027, after 490 fixes. Items marked "read" were found by
reading the code and have no test yet; look first whether a later fix covers them.

### Owner decisions

- The History page shows a bare address for a connection whose name was only reported by the program, which is every one while another app holds
  the DNS proxy. The live list and the command line show the reported name as "not confirmed"; the history stores none and needs a new field.
- A new rule with nothing chosen but Block can be created without a question, and then blocks every app. A test says this is a choice.
- A temporary rule is stored with its end date, so it lasts longer when the clock is set back. Pauses and program access are measured instead.
- Whether a settings lock also covers the question about a damaged startup file and "Do Nothing" on a new network.
- "Sites" are domains on the Map and hosts on Home, History and Apps, so the numbers differ. These three pages also ignore "All users".
- "Hide" on a list that was cut hides only the connections listed.
- The command line cannot make a rule for a tool inside another program (`--via` is missing), and `--destinations` does not name the tool.

### Seen or measured

- macOS often reports no amount for a connection shorter than about 0.1 s. Two builds on one Mac, twice in turn: 38 to 78 % of such connections
  got no report on the older, 38 to 88 % on the newer, so it is not ours. Rows without any amount say so now (issue 512). A site whose other
  connections were counted still shows too little, and nothing says so.
- One run of the `dns-resolver` tests hung for six minutes. 440 later runs did not, so the test and the cause are unknown.
- With 10,000 connections really open at once, further ones still get the fail mode's verdict.
- A silent connection of a program that still runs stays "active" until it makes room.
- After large changes of the window's width, the table on the History page stays wider than the window.
- A connection to the service lost within 0.4 s of "remove the list, keep its entries" can lose the app's note of it.
- A rule pair (path and signature) loses its pairing when it is exported for other apps, and a block given as an answer to a question is no pair.
- While the history is off, a connection hidden by hand is listed again after the filter reconnects.

### Read, not proven

- Adding a local range has no Undo. The DNS log's menu judges for one's own account only.
- A name typed for an online rule group may be lost when the service is away during its update.
- The tour leaves an ad list switched on that was ticked, added and then unticked after going back.
- A list can still block a site whose row says "Allowed" when a second list blocks the same site.
- After an administrator logs out during a Focus that holds questions, the Mac's profile may go on following that person's Focus.

### Needs a virtual machine or another setting

- Whether the DNS proxy comes back by itself after its extension was disallowed and allowed again in System Settings.
- A pause and program access over a real sleep and a real change of the clock.
- Larger text and increased contrast were not looked at.
