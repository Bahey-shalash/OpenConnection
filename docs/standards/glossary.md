# Glossary

One name per concept (CC-ARCH-02, FR-42). The folder of a package is named after its main product in kebab-case, and the
package name in `Package.swift` is that product in PascalCase. Module, target, product and bundle names did not change
with the folder renames of wave 7, so a module can still disagree with its folder; the table says where.

## 1. Modules

One row per package folder. Products are the SwiftPM products of the package (libraries, then executables). Test-support
libraries are listed because other packages' tests import them.

| Folder | Package | Products | What it is |
|---|---|---|---|
| `ports/` | `Ports` | `Clocks`, `FileSystemPort`, `HTTPTransport`, `GroupMembershipPort`, `PortsTestSupport`, `SharedTestSupport` | The ports (clock, file system, HTTP, group membership) with their live adapters, and the test helpers every package shares (`ScratchFolder`, `GoldenFile`, the integration tag). Depends on nothing. |
| `policy-core/` | `PolicyCore` | `PolicyCore`, `connection-policy` | The rule engine and configuration: rule model, matching, verdicts, lifetimes, profiles, the encrypted configuration store, blocklist parsing, and the Little Snitch `.lsrules` and backup import and export. A pure library. Its tool `connection-policy` evaluates synthetic flows from JSON. |
| `policy-wire/` | `PolicyWire` | `PolicyWire`, `AgentClient`, `PolicyWireTestSupport` | The wire contract: every XPC message type, the three RPC protocols (`AgentRPC`, `ProviderRPC`, `LifecycleRPC`), service names, the authorization table, `FilterFailMode`. `AgentClient` is the code-pinned XPC client the app and the command line use. |
| `policy-service/` | `PolicyService` | `PolicyService`, `PolicyServiceTestSupport` | The root policy service: the three pinned listeners, flow admission and decisions, prompts, configuration writes, traffic statistics hub, DNS telemetry, subscription refreshes. It owns the state; the filter, the app and the command line only talk to it. |
| `daemon-host/` | `DaemonHost` | `DaemonHost`, `openconnection-daemon` | The root daemon that hosts the service: reads `settings.json`, builds the runtime, starts the listeners and the schedulers. The executable target is `OpenConnectionDaemon`; the product is `openconnection-daemon`. |
| `filter-platform/` | `FilterPlatform` | `FilterPlatform`, `DNSProxyCore` | The network filter system extension: the content filter data provider, the XPC decision bridge to the service, the fail mode, and the DNS proxy provider. `DNSProxyCore` is the pure logic of the DNS proxy. The folder holds sources compiled into the extension by `deployment/generate.py`. |
| `endpoint-security/` | `EndpointSecurityPlatform` | `EndpointSecurityPlatform` | The Endpoint Security system extension: reports process start (`exec`) and end (`exit`) to the service on the lifecycle role. Needs Apple's separate entitlement, so the build can leave it out (`--no-endpoint-security`). |
| `dns-resolver/` | `DNSResolver` | `DNSResolver` | The DNS transports the proxy forwards over: UDP, TCP, DoT, DoH over HTTP/2 and DoQ, with failover between resolvers. |
| `process-identity/` | `ProcessIdentityBoundary` | `ProcessIdentityBoundary`, `ProcessIdentityTestSupport` | Audit-token process identity and code-signature facts. The folder says what it does, the module `ProcessIdentityBoundary` says where it sits; its C target is `AuditTokenSupport`. |
| `traffic-stats/` | `TrafficStats` | `TrafficStats`, `TrafficStatsTestSupport` | Traffic statistics and connection history in one encrypted store. The public suffix list (registrable domains) is its resource. The audit documents call the same code `monitor` and mention a second module, `ConnectionHistory`; since wave 5 there is one store and one module. |
| `geo-lookup/` | `GeoLookup` | `GeoLookup`, `geo-build` | The IP location database (`.ocgeo`), its monthly updater and builder, and the `geo-build` tool. The database file itself is not tracked. |
| `subscription-updater/` | `SubscriptionUpdater` | `SubscriptionUpdater` | Online blocklist and rule-group subscriptions: fetch, parse, schedule, last-good copies. |
| `app-updater/` | `OpenConnectionUpdater` | `OpenConnectionUpdater`, `make-appcast` | App updates: signed feed, download, admission checks, atomic install and rollback. `make-appcast` builds and signs the feed. The package keeps its product's name, which does not follow the folder's pattern. |
| `cli/` | `OpenConnectionCLI` | `openconnection`, `OpenConnectionCLI` | The `openconnection` command-line tool. It reaches the service only through `AgentClient`. |
| `app/` | `OpenConnectionApp` | `OpenConnectionKit`, `OpenConnectionApp` | The SwiftUI app: models, views, the menu bar, the alert window, settings. `OpenConnectionKit` is the library, `OpenConnectionApp` the executable. |
| `deployment/` | `OpenConnectionDeploymentChecks` | none | Not a shipped module. The Xcode project generator (`generate.py`), `build.py`, `verify.py`, `check.py` and the other scripts, the identifiers in `identities.json`, and a test-only package (`DNSSettingsConversion`) that checks the generated files. |

`blocklists/` (the built-in telemetry lists, plain text), `design/` (design direction and the Figma frames) and `docs/`
(this audit) are not packages.

Area documents in `areas/` keep the names they were written under (`service.md`, `platform.md`, `monitor.md`,
`updater.md` and so on). The mapping from the old folder to the new one is:

| Old folder | New folder |
|---|---|
| `clone` | `policy-core` |
| `wire` | `policy-wire` |
| `service` | `policy-service` |
| `daemon` | `daemon-host` |
| `platform` | `filter-platform` |
| `platform-es` | `endpoint-security` |
| `resolver` | `dns-resolver` |
| `identity` | `process-identity` |
| `monitor` | `traffic-stats` |
| `geo` | `geo-lookup` |
| `subscriptions` | `subscription-updater` |
| `updater` | `app-updater` |

The audit text, the `WORKLOG.md` files and the saved census (`test-census-before-wave-7.txt`) keep the old names where
they describe what was true when they were written. `deployment/test-census.py --compare` maps old package names to new
ones, so the saved record stays untouched.

## 2. Domain terms

| Term | Meaning here | Where it lives |
|---|---|---|
| **flow** | One network connection attempt the filter sees: a socket flow with an audit token (who), a remote endpoint (where), a protocol and a direction. The filter turns it into a `ProviderFlowEnvelope`, the service decides, the filter applies the answer. DNS queries are not flows in this sense; the DNS proxy has its own flows. | `policy-core`, `policy-wire`, `filter-platform` |
| **rule** | A stored instruction: who (process and helper identity, owner), what (destination, ports, protocol, direction) and the action (allow, deny), with a priority, a lifetime and an optional group and profile. Rules of the hide, notify and sound kinds belong to their own matchers and never decide a flow. | `policy-core` (`Rule`) |
| **prompt** and **alert** | The same thing seen from two sides. A **prompt** is the service's record of a flow that needs the user's answer (the action is *ask*): `fetchPrompts`, `answer`, `cancel`. An **alert** is what the app shows for it: the alert window, its countdown and its rule builder. Code and wire use "prompt", UI text and `Alert*` types in the app use "alert". | `policy-service`, `policy-wire`; `app` |
| **verdict** | An allow or deny the filter applies to a flow (`BridgeVerdict`), and the policy's answer before presentation (`Verdict`: action allow, deny or ask, with status and reason). A verdict is a result; a **decision** is the service's published verdict for a flow, and *no decision* is what the **fail mode** governs. | `policy-core`, `filter-platform` |
| **writer** | A user allowed to change the configuration. A writer is a user listed in `configurationWriterUserIDs`, or, when the list is empty, a member of the macOS `admin` group, decided once per connection (invariant X24). Other pinned users may read and answer their own prompts; a writer also answers for macOS's service accounts, such as root. | `policy-service` (`RequestAuthorizer`), `daemon-host` |
| **fail mode** | What the filter does with a flow when the service gives no decision (no bridge, a broken connection, a full table, silence): `allow` (default), `denyOnOverload` (deny only when its tables are full) or `denyAll`. One `NoDecision` case per situation. The setting is `settings.general.filterFailMode`. | `policy-wire` (`FilterFailMode`), `filter-platform` (`FailMode`, `NoDecision`) |
| **provider role** | The service listener that the network filter extension (content filter and DNS proxy) connects to, exporting `ProviderRPC`: flow decisions, reports, DNS observations, the active DNS profile, the fail mode. Pinned to the filter's signing identity. | `policy-service`, `policy-wire` |
| **agent role** | The service listener that the app and the command line connect to, exporting `AgentRPC`: reading and writing configuration, answering prompts, history, statistics. Pinned to the app's (or the tool's) signing identity. | `policy-service`, `policy-wire`, `AgentClient` |
| **lifecycle role** | The service listener that the Endpoint Security extension connects to, exporting `LifecycleRPC`: batches of process `exec` and `exit` events. Exists only when all three lifecycle settings are set. | `policy-service`, `endpoint-security` |
| **DNS proxy** | The `NEDNSProxyProvider` in the filter extension. It receives the system's DNS queries, answers blocked names, forwards the rest over `dns-resolver` transports, and reports what it did to the service. `DNSProxyCore` holds its logic; the DNS dashboard shows its last two minutes. | `filter-platform`, `dns-resolver` |
| **destination** | The remote side of a connection: a host name, domain or address (and port). In rules it is what a rule matches. In traffic statistics it is a table entry per remote host. In the app it is called a **place**, and the page **History** lists them. | `policy-core`, `traffic-stats`, `app` |
| **hidden** | A connection kept out of the monitor. Two meanings: a rule of the *hide* kind (`hideFromMonitor`) removes the connection from what the monitor shows, and the setting "Hide my connections from other users" keeps one user's rows from another user. The statistics store records hidden traffic under the label "Hidden Connections" so totals still add up. | `policy-core`, `policy-service`, `traffic-stats` |
| **profile** | A named set of rule groups to enable, with an operation mode, optionally tied to a network so it is chosen automatically (`automaticSwitching`, `unknownNetwork`). One profile is active at a time; the filter and the DNS proxy learn the active profile from the service. | `policy-core`, `policy-service`, `app` |
| **operation mode** | How an unmatched flow is handled: interactive (ask), silent allow or silent deny. | `policy-core` |
| **group** | A set of rules switched on and off together; a blocklist group is filled from a subscription. | `policy-core`, `subscription-updater` |

## 3. User-interface words

CC-ACT-13 is done: the rebuild of 29 December 2026 gave each thing one word. New text uses the word in the first column. The code keeps its
older names, which the last column lists.

| Word in the UI | What it names | Name in the code |
|---|---|---|
| **App** | A program that connects. The Advanced pages also say "program" for one without an app, such as `curl`. | `processPath`, `AppEntry`, `AppSubject` |
| **Site** | A server, site or address an app talks to. | `Destination`, `DestinationRecord`, `SiteEntry`, `blockSite` |
| **Place** | A city or country on the map. | `TrafficLocation`, `GeoMarker` |
| **Allow, Ask, Block** | The three decisions. "Deny" is not used in the UI. | `Action.allow`, `.ask`, `.deny` |
| **Question** | A connection that waits for an answer. | `AlertRequest` in the app, **prompt** in the service and on the wire |
| **App without a rule**, **an app you have not decided about** | An app without a rule for what it just tried, new or not. The choice Ask, Allow or Block is about these. | `OperationMode` (`interactive`, `silentAllow`, `silentDeny`) |
| **Focus** | What a person picked for a Focus in macOS' settings: a profile, and whether questions wait. The app hears it from macOS (`FocusFilter`) and tells the service, which decides. | `FocusChoice`, `ProfileInputs` |
| **held question** | A connection that would have asked during a Focus. It was refused and is reviewed after it. | `HeldQuestions` |
| **Balanced**, **Strict** | The two presets of the first run. Balanced lets apps without a rule through, Strict blocks them and keeps Apple's allowed. Other settings are "your own". | `FirewallPreset` |
| **Block Everything** | Ends every connection and lets no app open a new one until it is turned off. | `blockAllTraffic` |
| **Sites You Blocked** | The person's own list of sites, also where its name shows | stored as `My Blocklist` (`myBlocklistName`), shown by `shownName` |
| **List**, **blocklist** | Sites blocked for every app, built in or kept up to date from the web. | blocklist `RuleGroup`, **subscription** for the online source |
| **Map** | The page and the window with the map and the list of connections. | `Monitor*`, `MainDestination.activity` |
| **History** | Every site each app has connected to. | `DestinationsView`, `DestinationLog` |
| **Menu bar panel** | What opens from the menu bar item. As a window it is "OpenConnection Panel". German: "Menüleisten-Feld". | `MenuBarContent`, `AppWindow.controlCenter` |
| **New** | Rules and list entries you have not looked over yet, marked with a blue dot. | `unapproved`, `RuleSidebarItem.unapproved` |
| **Background service** | The service that keeps the rules and decides. | policy service, `policyDaemon` |
| **Parts** | What OpenConnection installs: network filter, DNS proxy, background service, packet filter monitoring. | `ActivationComponent` |
| **Map Center** | The map's centre point, in American spelling. | `centre` |
| **Block Listed Sites in DNS** | The switch that stops listed sites from being looked up, everywhere by this one name. | `DNSSettings.dnsBlocking` |
| **Lookup** | An app asking for the address of a name. "Query" is not used in the UI. | DNS query |
| **DNS server**, **backup DNS server** | Where lookups go, and where they go when the first one fails or is slow. | primary and secondary **resolver** |
| **DNS Dashboard** | What the DNS proxy did in its last two minutes. The only thing called Dashboard. | `DNSDashboardView` |
