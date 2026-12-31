# macOS network filter and DNS proxy

The network filter and DNS proxy system extension, connected to `PolicyService` over code-pinned XPC. The app installs it and turns it on.
It has run only in a test VM with System Integrity Protection and code-signing enforcement off, never on a normally secured Mac.

## Layout

Two targets. `DNSProxyCore/` is the DNS proxy's logic without NetworkExtension (settings, routing, the query pipeline, flows, blocking, telemetry and `DNSProxyComposition`); the filter extension and the host app link it as a module. The files at this folder's root are `FilterPlatform`, the NetworkExtension side, which the deployment project compiles into the filter extension. The filter provider is split into the NE adapter (`FilterDataProvider.swift`), the held-flow rules (`FlowDecisionTable.swift`) and the link to the service with its pauses and the wait of an outage (`BridgeConnection.swift`); `CapturedFlow.swift`, `FailMode.swift`, `DecisionBridge.swift` and `ClockTimer.swift` hold the values and ports they share.

`FilterDataProvider.swift` extracts a real `NEFilterSocketFlow` UUID, source-app/source-process audit tokens, initial direction, socket protocol/family/type, endpoints and separately labeled asserted hostname. The provider pauses admitted flows, calls an asynchronous `DecisionBridge`, and resumes with a concrete allow/drop verdict. `FlowNames.swift` gives a flow a name of its own when macOS uses an identifier again. The provider bounds pending decisions, times out, suppresses late/duplicate replies and cleans startup/shutdown state.

`XPCDecisionBridge.swift` implements that bridge against the service's separate provider-role `ProviderRPC` endpoint. It:

- Configures an explicit Mach service name and mandatory `PeerCodePin` before resuming its XPC connection. The daemon independently pins provider clients.
- Completes startup only after an authenticated `ready` round trip. Startup, polling and individual decisions have finite deadlines.
- Sends only captured audit-token bytes, numeric endpoint, direction, transport, flow UUID, observation timestamp and asserted hostname. It does not accept or synthesize path, UID, trust, verified-hostname or session claims.
- Requires both tokens, consistent IPv4/IPv6 family, TCP/UDP protocol and socket type, known direction, and a numeric remote endpoint. A flow whose facts cannot be turned into an envelope gets no service decision and is handled by the fail mode (below); names are not resolved as a fallback. Scoped IPv6 strings and non-TCP/UDP flows remain unsupported by this boundary.
- Binds every decided response to its exact UUID and rejects a decided Ask, inconsistent state or malformed/oversized payload. For a question it leaves one `poll` call open with the service, which answers it with the decision; an idle wait costs nothing, and the answer arrives at once. An older service that answers `pending` straight away is asked again every 0.25 s.
- Ends for good when its transport or startup fails, and then answers no flow: the provider still holds them and asks the next bridge (below). Bounds active/pending state.
- Retires canceled requests again when a late admission response arrives, closing that cancellation race. Connection teardown closes the daemon's provider owner. Stop and cancel suppress the abandoned callbacks.

**When the service goes away.** launchd starts it again and it listens after about 0.3 s, so nothing is guessed in the meantime. The
provider connects again at once and then after 0.25, 0.5, 1, 2 and 5 s. A message sent to a service that is still starting waits at
launchd; the later attempts are for when that does not work. The connections that waited for an answer, and new ones, stay paused and the
next bridge is asked about them, the oldest first. They wait at most 3 s from the start of the outage, all together and not each; then
they get the fail mode, and so does every later one at once. The start of the filter counts as an outage until the first bridge is there.
Only a connection that lasted 10 s ends an outage, so a service that keeps crashing holds connections up once. The time a connection waited
comes off its own limit (a paused UDP flow is dropped by macOS after 10 s), and one that a question was open for ends denied when that is
over, as without an outage. macOS refuses the connection at once when launchd has no job for the service; that does not end the wait
early, because the job is missing for a moment too while the app restarts the service. The service lets 64 connections of one program wait for an answer and denies more that would ask; after an outage
that is the same as at any other time. No timer runs while a bridge is connected and nothing waits.

**Fail mode.** Every situation that ends without a service decision (no bridge, a service that did not come back in time, a silent or
malformed reply, a flow without an envelope, the pending or tracked table full, and the rest listed in `NoDecision`) is
decided by one `FailMode` in `FailMode.swift`, from the setting `settings.general.filterFailMode`: `allow`
(the default), `denyOnOverload` (deny only when the tables are full) or `denyAll`. A non-socket flow and a stopping
provider always allow. The filter learns the mode from the service over `filterAvailability`, keeps the last mode it
learned while the service is away, and saves it (`SavedFailMode`), so it starts with that mode after a restart of the Mac or the
extension. Only a first start, before the service has answered once, allows. An alert nobody answers
is still denied at its deadline.

**Running connections.** A flow that was allowed is not out of reach. The bridge leaves one `flowsToEnd` call open with the service, which
answers it when Block All is switched on or a new rule or blocklist denies connections it allowed before; the provider drops them with
`update(_:using:for:)`. Switching to a mode that blocks or asks ends nothing, because no rule covers those connections and the person may
have allowed them one by one. An idle filter asks nothing: the call waits in the service.

A flow that the fail mode let through (no service yet, a full table) is not left alone either: the provider asks about it again (`readmit`) as
soon as a bridge is connected, and drops it when a rule, Block All or Block mode denies it. In Ask mode nobody is asked about a flow that runs
already. After a service restart the open flows are announced again, so they stay in the monitor and can still be ended.

The service, not this client, resolves full audit tokens to authoritative process identity and user/session ownership before evaluating policy. The service's agent interface is a separate role; possession of a user-agent connection does not grant provider flow-injection authority.

## Statistics

The resumed verdict sets SDK `shouldReport = true` and `.low` statistics frequency. `handle(_ report: NEFilterReport)` forwards only `.statistics` and `.flowClosed` events with the OS-supplied cumulative `bytesOutboundCount` and `bytesInboundCount`. New-flow events are not converted into invented zero-byte traffic observations. Asserted hostnames stay unverified.

The XPC bridge retains service-decided flow leases until close reporting or teardown, serializes reports per flow, coalesces queued cumulative snapshots, rejects counter/time regression, and retires after close acknowledgement with a bounded cleanup timer. A missing/rejecting history store is not reported as a successful saved observation; this implementation has no disk retry queue. Timeout/transport-denied requests are retired without fabricated statistics and are not currently represented in history. These are explicit coverage gaps.

The NE report hook is compile-checked against the installed SDK. Tests exercise real XPC transport and history ingestion using clearly synthetic counter observations; they do not establish that an activated system extension is receiving OS reports or that counter semantics are exact.

## Entry point and configuration

`XPCFilterDataProvider` has Objective-C runtime name `OpenConnectionXPCFilterDataProvider`. The signed extension target must include this provider class and the required NetworkExtension bundle metadata. Its signed Info.plist must define:

- `OpenConnectionPolicyServiceName`: installed daemon's provider Mach-service name.
- `OpenConnectionPolicyTeamIdentifier`: actual signing team of the daemon.
- `OpenConnectionPolicyBundleIdentifier`: actual daemon code identifier.

These values construct a developer/team/code-identifier requirement. Missing or invalid metadata refuses startup; there is no unpinned localhost fallback. Exact code-directory hashes are supported by the bridge initializer for controlled local testing. Deployment/update must provide and authenticate real product identities and corresponding provider-side pins.

`deployment/generate.py` embeds the extension in the app and takes the signing team as an option; the app activates it, and macOS asks the
user to approve it.

## Build and test

`DNSProxyCore` builds in Swift 6 mode. `FilterPlatform` builds in Swift 5 mode with Swift 6's complete concurrency checking: Swift 6 mode hides the pre-macOS-15 datagram calls of `NEAppProxyUDPFlow` that `NEUDPFlowIO` uses, and their replacements are a change to the live DNS path. The only `@unchecked Sendable` conformances are in `ReviewedSendables.swift`, each with its reason. The tests build in Swift 5 mode. ```sh
swift test --package-path filter-platform
```

The tests cover readiness and allow decisions, pending-prompt polling, cancellation and late admission, timeout and shutdown cleanup, wrong code pins, admission of OS facts, reply binding and cumulative counters.

## Limits of the filter

The provider uses an 8 second UDP and a 30 second TCP deadline (the SDK documents a 10 second limit for a paused UDP flow), and the bridge 7 and 29 seconds. Not tested: a release signed with Developer ID on a normally secured Mac, VPN coexistence, report delivery and performance in production.

## DNS proxy provider

Built on the SDK headers and the `../dns-resolver` package.

Files:

- `DNSProxyProvider.swift`: `XPCDNSProxyProvider`, Objective-C name `OpenConnectionDNSProxyProvider`, an `NEDNSProxyProvider` subclass. `handleNewFlow` accepts `NEAppProxyTCPFlow` and `NEAppProxyUDPFlow`, takes `metaData.sourceAppAuditToken` as the origin, and hands the flow to the engine. It returns false (the system then resolves the flow itself) when unconfigured, stopped or at the flow limit, so DNS availability is preferred over interception. It starts and stops what `DNSProxyComposition` builds. The service channel is `XPCDNSObservationSink.swift` with its requests in `XPCDNSServiceRoles.swift`; `DNSProxySystemResolvers.swift`, `NEDNSFlowIO.swift` and `DNSStoredSettings.swift` hold the system resolvers, the NE flow adapters and the settings fetch.
- `DNSProxyCore/DNSProxySettings.swift`: strict, versioned settings dictionary (explicit primary/secondary with DoT/DoH/DoQ/UDP/TCP, SPKI pin, server name, DoH URL; or `system`; secondary delay, query timeout, idle timeout, UDP payload cap, flow and in-flight limits, attribution on/off). Unknown keys, wrong types, bool-as-number and out-of-range values are rejected. **There is no built-in resolver:** a missing or invalid configuration refuses to start. Host and extension share this one module.
- `DNSProxyCore/`: `DNSQueryHandler` (one query to one reply), `DNSReplyBuilder`, `DNSStreamFrameBuffer`, `DNSBlockGate`, the injectable `DNSUpstream` and `DNSObservationSink`, and counters, one file each. `ResolverUpstream` is the production upstream: `FailoverResolver` plus `NetworkDNSTransport` (UDP with truncation retry over TCP, DoT, DoH, DoQ, secondary racing).
- `DNSDetourNames`: questions that tell macOS or Firefox about another DNS server (`resolver.arpa`, `use-application-dns.net`) get an empty answer from the proxy. Seen in the test VM: with the answer of Quad9, `mDNSResponder` contacted that server itself after a network change. An `onion` name gets "no such name" from the proxy and is never sent on (RFC 7686).
- `WiFiLogin`: `captive.apple.com` and its alias `captive.g.aaplimg.com` (a simple router answers with the alias alone), and every lookup of the programs behind macOS's Wi-Fi login window (`com.apple.CaptiveNetworkAssistant`, `com.apple.captiveagent`), go to the network's own server, whatever its address, because no other server can be reached before the login. Measured in the test VM with the encrypted servers blocked: before this, `captive.apple.com` had no answer after 10 s, so the window would never appear. The user's exceptions, site blocking and VPN domains come first, and these lookups count as an exception in the log. **Not proven:** that the lookups of the page inside the window carry one of the two identifiers; that needs a real Wi-Fi with a login page.
- `DNSLocalNames`: names only the network itself knows go to its own server, unencrypted, while everything else is encrypted: `ipv4only.arpa` (RFC 8880), `home.arpa` (RFC 8375), `internal` and reverse lookups of private and link-local addresses (RFC 6303), the endings routers and companies use without an assignment (`lan`, `home`, `corp`, `intranet`, `private`, `localdomain`; RFC 6762 appendix G), and the router names `fritz.box` and `speedport.ip`. A one-word name stays encrypted: a browser looks up a word typed in its address bar. They come after the user's exceptions and a VPN's domains, and count as an exception in the log. Except for `ipv4only.arpa`, they go only to a server with a private address: if the Mac was given a public one, they stay encrypted. If the chosen encrypted server is itself on the network, it keeps them. The domain a network announces is not used, because a hostile network could announce a real site's domain to get it sent unencrypted.
- `DNSProxyCore/DNSProxyFlows.swift`: `DNSProxyEngine` and the NE-free flow I/O protocols. UDP and TCP sessions, bounded in-flight queries, idle timeout, flow limit, orderly stop.

Behaviour, all unit-tested without a network:

- **Replies are deliberate DNS results.** Responses and packets shorter than a header are dropped; unparsable queries, zero or several questions, TC-flagged queries and non-OPT additionals get FORMERR (transaction ID echoed); other opcodes NOTIMP; AXFR/IXFR REFUSED; resolver timeout, total failure, a mismatched transaction/question, a garbage reply or an upstream TC reply become SERVFAIL. Error replies echo the client's raw question bytes (0x20 casing survives) and keep an OPT record when the query had one.
- **Truncation to TCP.** A UDP answer larger than the client's EDNS buffer (512 without EDNS, capped by `maximumUDPPayload`, default 1232) is replaced by an empty TC reply with the question echoed, so the stub resolver retries on a TCP flow, where the whole answer is delivered. The resolver package separately retries TCP when the *upstream* UDP answer is truncated. TCP framing handles split, coalesced and pipelined messages; a frame shorter than a header closes the flow.
- **Cache recording.** After a delivered answer (not a truncation stub), the exact query and response bytes go to the sink, which carries them with the flow's audit token to the policy service. The service resolves the token to process instance and user, registers them in `DNSHostnameCache` (TTL, CNAME chain, rebinding, negative caching are that class's logic) and later looks up `verifiedHostnames` when a socket flow for the same process instance is admitted. Recording is best effort and bounded by a 250 ms timeout: a slow or absent service never delays or alters an answer, it only leaves later flows without a verified name.
- **IPC.** `XPCDNSObservationSink` uses the existing provider-role endpoint and the same Info.plist pin metadata as the filter bridge. It connects lazily, sends DNS bytes only after a `ready` round trip (a reply is accepted only from a peer meeting the code requirement, whereas a request can reach the wrong peer first), connects again at once after a loss and then after the filter's growing pauses, at most 2 s, and never replays an observation.

Tests cover handler outcomes, truncation then TCP retry through the real session code, EDNS caps, malformed and unsupported queries, upstream timeout and mismatch, cancellation, hanging and failing sinks, observation reaching a real `DNSAttributionService`, UDP/TCP session fakes (batching, overload drop, idle close, half-close, malformed framing, flow limit, stop during a stuck query), strict settings, system-resolver mapping, and the real code-pinned XPC path including wrong pin, dead service and forged responses.

**Not tested:**

- The `nw_endpoint_t`-based datagram methods are not imported into Swift, so the UDP adapter uses the deprecated `readDatagrams`/`writeDatagrams(sentBy:)` pair (deprecation scoped to those two methods, endpoints carried opaquely). Their behaviour on macOS 15.4 and later is untested.
- Whether `sourceAppAuditToken` on a DNS flow identifies the application or `mDNSResponder`. If it names the resolver daemon, attribution scoped to a process instance will not match later app flows. This is the main runtime risk for hostname attribution.
- A single configured network scope is used; there is no per-network separation. Hostname-configured resolvers are recorded with the placeholder resolver address 0.0.0.0, because the transport does not expose the connected address.
- No authenticated DoT/DoQ exchange with an Internet resolver, no ECH or DNSSEC claims, no mDNS or search-domain handling.

## DNS exceptions and per-profile settings

"Add Exception for Domain" sends a domain's lookups unencrypted, to a given server or the system DNS, for one profile or all profiles. "Disable in Profile" turns encryption off while that profile is active. How they behave:

- *Matching.* An exception for `example.com` covers `example.com` and every subdomain, on label boundaries (`notexample.com` is not covered), case-insensitive (0x20 casing is folded), trailing dot ignored. Names are ASCII; internationalised names must be given in punycode. Single-label names such as `lan` are allowed (the app's editor requires a dot; the proxy is looser because private suffixes are the usual use). No wildcards or regular expressions.
- *Where an exception goes.* With a server: that IP, plain UDP port 53, TCP retry on truncation, no secondary. Without: the system resolvers (below). An exception **never falls back to the encrypted resolver**: if the OS reports no system resolver the query is answered SERVFAIL, because sending a private name to a public resolver is the leak exceptions exist to prevent.
- *Precedence per query.* (0) names of one network only, unless an exception names a server for them (below); (1) exceptions whose profile scope is "all" or the active profile: the longest matching domain wins, and at equal length a profile-specific exception beats an all-profiles one; (2) the active profile's own setting, if it has one; (3) the base resolvers. So an exception still applies while a profile has encryption off.
- *Duplicates.* One exception per (domain, profile scope); a second is rejected when the settings are decoded, so the list order never matters.
- *Per-profile resolver settings.* `profiles[id]` is either `encryptionOff` (queries go to the system resolvers) or `resolver(primary, secondary)` (the profile has its own, possibly encrypted, resolvers). A profile without an entry uses the base resolvers.
- *"System resolver".* The servers in `NEDNSProxyProvider.systemDNSSettings`, mapped by the existing `DNSProxySystemResolvers`: first server primary, second server secondary. They are refreshed on every accepted flow so a network change is followed; they are unencrypted unless the system configuration itself is DoT/DoH.
- *Names of one network only.* A VPN or a configuration profile can bring a resolver for some domains (`matchDomains`, or `SupplementalMatchDomains` in the dynamic store). Those names go there and nowhere else, before the active profile and the base resolvers: a public resolver does not know them and should not hear them. A server the user named in an exception still wins. Search domains do not count, because any network can send them. An entry for all names (an empty match domain) counts as a general resolver from the NetworkExtension view and is skipped in the dynamic store, where the global configuration already has the general one. Not run with a real VPN.
- *Limits.* 1024 exceptions, 256 profiles, profile ids of 1 to 128 bytes without control characters.

**Implementation.**

- `DNSProxyCore/DNSProxyRoutingModel.swift`: `DNSDomain`, `DNSExceptionRule`, `DNSProfileDNS`, `DNSRoutingTable` (a pure `decide(name:activeProfile:)`). No NetworkExtension or PolicyCore dependency; the host app links it with the settings.
- `DNSProxyCore/DNSProxyRouting.swift`: `DNSRoutedUpstream`, the production `DNSUpstream`. It parses the question name, picks the route, builds one upstream per distinct resolver set (cached) and counts base/profile/exception routes. The active profile is read per query, so a change applies to queries that start afterwards; queries in flight finish on the route they began with. `DNSActiveProfileSource` and `DNSActiveProfileWatcher` (wait to be told, keep the last profile when the source fails) are the hook for a provider-side source.
- `DNSProxySettings`: new keys `exceptions`, `profiles`, `activeProfile`, and `bootstrapAddress` inside resolver endpoints. Strict decoding as before (unknown keys, wrong types, duplicates, bad IPs and domains are rejected). Settings without these keys decode and behave exactly as before; schema version stays 1.
- `XPCDNSProxyProvider.startProxy` builds the router from the settings; `handleNewFlow` refreshes the system resolvers; the watcher switches the profile on a running proxy.

**How a profile change reaches the provider.** Over the service channel, without a restart (next section). Settings-level DNS data (exceptions, per-profile disable) reaches the host through `AppSettings.dns`; the app maps it with `deployment/Sources/DNSSettingsConversion.swift`.

Tests cover domain normalisation and label-boundary matching; rule validation; every precedence case (longest domain, profile-specific beating all-profiles, inactive-profile exception ignored, profile override only for the active profile, exception beating encryption-off); real `DNSQueryHandler` driving the router with recording upstreams (per-name routes and secondaries, profile flips between queries, starting profile from the settings snapshot, SERVFAIL and no encrypted fallback without a system resolver and recovery when one appears, system-resolver changes followed, one upstream built per route, concurrent queries during flips); the watcher keeping the last profile when its source fails; property-list round trip and 20 strict-decoding rejections for the new keys.

Seen in the running extension (macOS 27.3.1 in a VM): blocked names, encrypted lookups switched on and off without a restart, names of the home network going to the router. A real VPN is not tested. Reverse queries (`in-addr.arpa`, `ip6.arpa`) are ordinary names to the matcher; those of private addresses go to the network by themselves (`DNSLocalNames`).

## Active profile and settings over the service channel

The service answers `ProviderRPC.activeDNSProfile(withReply:)` with `ActiveDNSProfileReply{profileID?, changedAt?, settingsRevision?, stateID?}` and nothing about rules or modes; an error string (no data) means the service cannot answer. `XPCDNSObservationSink` (same lazily connected, code-pinned channel as the DNS attribution; the class now also conforms to `DNSActiveProfileSource`) calls it, and `XPCDNSProxyProvider.startProxy` installs a `DNSActiveProfileWatcher` over that channel. So a profile switch reaches the running proxy at once **without a restart**, and the saved settings' `activeProfile` is only the starting value. A failing channel (service down, handshake not finished, wrong pin, malformed answer) throws and the watcher keeps the last profile; "no active profile" is a successful nil answer. Without attribution the channel is still created when the bundle metadata is present; if it is absent the profile stays at the value in the settings. 

**Told, not asked.** The watcher hands the `stateID` it has to `ProviderRPC.nextDNSState` and leaves that call open. The service answers when the profile, the settings or the rules changed, or when somebody began to look at the statistics; every answer also wakes the `DNSTelemetryReporter`. With nothing going on the proxy wakes for neither. The call ends with the connection; then, and from a service without a `stateID`, the state is asked for every 2 s. After five minutes the proxy asks from the start, so a change nobody announced is found too.

**Changed settings** take the same way. macOS 27.3 does not start a running DNS proxy again when its configuration is saved, so a proxy that read its settings only at the start kept the old ones: "Encrypt lookups" said it was on while every name could be read on the network. The reply now also carries `settingsRevision`. With every new number the watcher has the provider fetch its settings again (`adoptStoredSettings`), and the provider builds a new engine beside the old one and swaps them, so no lookup passes the proxy meanwhile. 

- **What a start uses**, in this order: what the service answers, the proxy's own saved copy, the options macOS passes (saved when the proxy was last turned on, so the oldest), the system resolvers. An answer this version cannot run counts as none and does not replace the copy.
- **The active profile** in the settings is the one of the moment the app wrote them, so the service puts the current one in its place, and a profile switch makes the proxy fetch and save its copy again. The new engine of a change asks for the profile before it takes over.
- **What runs is reported, not assumed.** Every metrics report carries `DNSProxySettings.fingerprint`, the SHA-256 of the settings without the active profile. The service keeps the newest proxy connection's in `FilterVerificationStatus.dnsProxySettingsFingerprint`, and the app says "Active" only when it equals the fingerprint of the settings on its page.
- **A server that does not encrypt** (UDP, TCP) is refused as first, backup or profile server, by the app's check, the conversion and the strict decoder here, so settings written by the command line tool cannot get round it. Exceptions still name plain servers.

Tests (`XPCDNSObservationSinkIntegrationTests`, `DNSActiveProfileWatcherTests`): the source follows set/clear/set across the real code-pinned XPC boundary; the watcher switches a running router; a service without a profile source keeps the last profile instead of answering nil; a wrong service pin never yields a profile; a dead service fails fast and backs off. In the running extension (VM) a change of the settings takes effect within a few seconds.

The Endpoint Security extension lives in `../endpoint-security/` (its own package and README). Logging: `startProxy` failures are logged under the `dns` category (`Log.error`).

## DNS dashboard and log producer

`DNSProxyCore/DNSQueryEvent.swift`, `DNSDescribe.swift`, `DNSTelemetryCollector.swift`, `DNSMetricsAggregator.swift` and `DNSTelemetryReporter.swift` (the collector only stores; the aggregator builds the snapshot from a copy). The extension produces metrics and log entries and sends them to the daemon; the dashboard shows the last 2 minutes on four cards (system summary, primary, secondary, exception resolver). The service side is described in `../policy-service/README.md`.

- `DNSQueryHandler` takes an optional `telemetry` recorder. Each query yields one `DNSQueryEvent`: start time and duration, name and type (as the wire parser gives them: lower-case, non-printable bytes as `\DDD`), channel, outcome (answered, truncated, timeout, serverFailure, noResolver, formatError, notImplemented, refused, dropped, cancelled), the resolver that answered, the route, whether the secondary answered (`FailoverResolver`'s `usedSecondary` now travels in `DNSUpstreamAnswer`), response code, an answer summary ("A 192.0.2.1, CNAME cdn.example (+2 more)") and a message that contains no system error text. `DNSRoutedUpstream` attaches the route (`DNSRouteInfo`: exception / profile / base, whether it is unencrypted, the configured primary and secondary) to answers and, through `DNSUpstreamFailure`, to failures; a query to an exception server or through a profile with encryption off belongs to the **Exception Resolver** card (unencrypted), others to primary or, after failover, secondary.
- `DNSTelemetryCollector` keeps the last 2 minutes of events (bounded at 20 000) and computes the `DNSMetricsReport`: query, answered, failed, refused, format-error, dropped, truncated, aborted counts, running queries, average and maximum response time, queries per route and per resolver protocol; per resolver card completion/success/failure counts, secondary-usage count (the primary card shows how often it was passed over), last failure and when, run length of the latest result, endpoint and protocol (cards appear with the configured endpoint before the first query), DoH shows HTTP/2. Log records are buffered (512) only while the service says logging is active.
- `DNSTelemetryReporter` sends the metrics every 2 s while somebody looks at them or at the log, else when the service calls for them and after five minutes at the latest, through `XPCDNSObservationSink` (now also a `DNSTelemetrySink`: `ProviderRPC.sendDNSMetrics` / `sendDNSLogEntries` over the same lazily connected, code-pinned channel, with the same handshake and back-off). The ack of each call switches log production on or off, and the ack of the metrics empties `DNSBlockGate`'s cache when the service's policy changed. A failed send drops the batch; nothing is replayed or queued beyond the bounds. Without bundle pin metadata there is no channel and no telemetry.
- Not stored: the collector and reporter keep nothing across a proxy restart.

Tests cover handler events, routes through the real `DNSRoutedUpstream`, the collector's windows, cards and bounds, the reporter's ticks and drop-instead-of-replay, and the whole chain over real XPC. Not tested: whether the OS passes the application's or `mDNSResponder`'s audit token on DNS flows (the process column of the log depends on it).
