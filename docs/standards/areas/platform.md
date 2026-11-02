# Platform: network filter, DNS proxy and Endpoint Security extension

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 36 findings below, 17 are closed,
> 19 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#plat). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `filter-platform/` (network filter data provider, XPC decision bridge, DNS proxy) and `endpoint-security/` (Endpoint Security
extension); 28 files, 5,112 lines (2,835 source, 2,277 tests). `filter-platform/` has 10 source files (2,468 lines) and 10 test files
(2,051 lines). `endpoint-security/` has 7 source files (367 lines) and 1 test file (226 lines). Findings about the Endpoint Security
extension use the same `PLAT` code and are marked **(ES)** in the title.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | The DNS stack is split along real seams, but `FilterDataProvider` mixes the NetworkExtension adapter with the pending-flow table, timers, reconnect and the fail-open policy, and `XPCDNSObservationSink` is six XPC clients in one class. |
| O Open/closed | Mixed | Ports (`DNSUpstream`, `DNSFlowIO`, `DNSBlockChecking`, `ProcessLifecycleSource`) are real extension points, but every setting key is written in three places and two `default:` branches hide new cases. |
| L Liskov substitution | Good | Every protocol states its contract in a doc comment and the handler re-validates what an upstream returns instead of trusting it. |
| I Interface segregation | Mixed | The filter and DNS ports are small, but all three XPC clients talk through the 11-requirement `ProviderRPC`. |
| D Dependency inversion | Weak | The pinned XPC client exists three times, the fail-open decision is spread over nine sites, pure DNS logic shares a module with NetworkExtension and is compiled into the app by file path, and a test double ships in production. |
| Clean code | Weak | 82 lines over 160 characters (one of 306), 6 nesting levels, 33 `try?`, 24 `@unchecked Sendable` outside any allow-list, and a literal 30/8 second limit written twice. |
| Tests | Mixed | The DNS logic and the XPC bridge have real behaviour tests, but `FilterDataProvider` (the fail-open timers and the 256-flow cap) has none, 19 tests sleep, and six assert on wall-clock time. |

## 1. Summary

- **The filter provider is not a thin adapter, and it is the one security-relevant path with no test.**
  [`FilterDataProvider.swift:87-225`](../../../filter-platform/FilterDataProvider.swift#L87) owns the pending-flow map, two timers per flow, the 256-flow cap, the reconnect back-off and the allow/deny mapping, and it calls `resumeFlow` directly. No test file names the type (0 matches in `filter-platform/Tests` and `deployment/Tests`). See SRP-PLAT-01 and TST-PLAT-01.
- **What happens when the XPC decision does not arrive is "allow", in nine places, with no single owner.** The bridge has `static let serviceUnavailableVerdict = BridgeVerdict.allow` ([`XPCDecisionBridge.swift:26`](../../../filter-platform/XPCDecisionBridge.swift#L26)), the provider writes `.allow()` literally at [`FilterDataProvider.swift:173`](../../../filter-platform/FilterDataProvider.swift#L173), [`:186`](../../../filter-platform/FilterDataProvider.swift#L186) and [`:138`](../../../filter-platform/FilterDataProvider.swift#L138), and a malformed envelope, a full table (256) or a failed JSON encode also end in allow. Only an alert the service reported as open and that nobody answered is denied ([`XPCDecisionBridge.swift:149-158`](../../../filter-platform/XPCDecisionBridge.swift#L149)). The choice was made on purpose after the 27 October 2026 live outage. The risk is that the choice has no name, and that 256 pending flows turn it into a machine-wide allow (DIP-PLAT-03).
- **Two confirmed and three plausible defects.** A cancelled timer in `DNSBlockGate.verdict` reports `.unavailable` and can drop a block and suspend blocking for one second (BUG-PLAT-01). The provider registers the bridge's failure handler after it publishes the bridge, so a failure in that window leaves a dead bridge with no reconnect (BUG-PLAT-02). Three more are plausible: a flow whose remote text does not match its socket family is allowed unchecked (BUG-PLAT-03), a stop during the DNS start retry leaves a proxy running (BUG-PLAT-04), and a flow can be resumed before the provider returns `.pause()` (BUG-PLAT-05).
- **The DNS stack is well factored where it matters.** Flow I/O, upstream, attribution sink, block checker and telemetry sink are separate small protocols ([`DNSProxyFlows.swift:6-21`](../../../filter-platform/DNSProxyFlows.swift#L6), [`DNSProxyCore.swift:18`](../../../filter-platform/DNSProxyCore.swift#L18), [`:46`](../../../filter-platform/DNSProxyCore.swift#L46), [`:327`](../../../filter-platform/DNSProxyCore.swift#L327)). Routing precedence is a pure value type ([`DNSProxyRoutingModel.swift:97-119`](../../../filter-platform/DNSProxyRoutingModel.swift#L97)). The blocking decision lives in the service, not here (FR-03 and FR-04 hold for DNS blocking).
- **Pure logic and NetworkExtension code share one module, and the app compiles part of it by file path.** `DNSProxySettings.swift` and `DNSProxyRoutingModel.swift` are listed as source files of the app target (`deployment/project.json:43,46` (generated, not tracked)). Nothing in `filter-platform/` forces the pure files to stay free of NetworkExtension, and the filter extension target lists the same files again ([`deployment/generate.py:62`](../../../deployment/generate.py#L62)). See DIP-PLAT-01.
- **The pinned XPC client is copied three times.** Service-name validation ([`XPCDecisionBridge.swift:56`](../../../filter-platform/XPCDecisionBridge.swift#L56), [`DNSProxyProvider.swift:272`](../../../filter-platform/DNSProxyProvider.swift#L272), [`XPCLifecycleSender.swift:21`](../../../endpoint-security/XPCLifecycleSender.swift#L21)), the three Info.plist keys, the one-shot reply gate (`ReplyGate`, `ProfileReplyGate`, `Gate`, `Once`) and the `activeConnection`/`drop` pair repeat. The copies already differ: the sender has no `handshaking` flag. See DIP-PLAT-02.
- **Every `@unchecked Sendable` is guarded, but none is in an allow-listed file.** 18 in `filter-platform/` and 6 in `endpoint-security/` all sit on a lock or a serial queue (or hold only immutable references). Both packages and the Xcode filter target build in Swift 5 mode, so the compiler checks none of them. The one `nonisolated(unsafe) static var` is a hook nobody sets ([`DNSProxyProvider.swift:163`](../../../filter-platform/DNSProxyProvider.swift#L163)). See CC-PLAT-01.
- **Size is a line-width problem more than a function problem.** Three functions are over 40 lines, but 82 production lines are over 160 characters, the worst being a 12-parameter initializer on one 306-character line ([`FilterDataProvider.swift:27`](../../../filter-platform/FilterDataProvider.swift#L27)). Nesting reaches 6 in `runDatagram`, `runStream` and `connectBridge`.
- **Time is mostly real.** 10 `Date()` sites, `DispatchTime.now()` in the flow idle tracker and the query handler, and 16 timers on real queues or `Task.sleep`. `DNSBlockGate` and `DNSTelemetryCollector` take a clock, which is why they are the best-tested timing code in the area. Everything else is tested by sleeping (19 sites, three kinds) and by `XCTAssertLessThan(Date()...)` (6 sites, 7 with the ES test). See CC-PLAT-05 and TST-PLAT-02.
- **The Endpoint Security extension is small and clean.** Six files, 367 lines, one concept each, observation only (`NOTIFY_EXEC` and `NOTIFY_EXIT`, so it cannot block anything), a bounded relay that counts what it drops. Its weaknesses are the third XPC copy, a test double compiled into the extension ([`ProcessLifecycleSource.swift:27-47`](../../../endpoint-security/ProcessLifecycleSource.swift#L27)) and a real client that has never run.

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `filter-platform/FilterDataProvider.swift` | 186 | `CapturedEndpoint`, `CapturedFlow`, `BridgeVerdict`, `DecisionBridge`, `FilterDataProvider` | OS flow facts, the bridge port, NE provider, pending table, timers, reconnect | NetworkExtension, Network, Darwin | Split: flow facts, decision table, NE adapter |
| `filter-platform/XPCDecisionBridge.swift` | 256 | `XPCBridgeError`, `XPCDecisionBridge`, `XPCFilterDataProvider` | Pinned XPC client for filter decisions and reports, envelope validation, entry subclass | PolicyService, PolicyCore, ProcessIdentityBoundary, ConnectionHistory | One concept, XPC client for one role; extract the shared channel |
| `filter-platform/DNSProxyProvider.swift` | 398 | `DNSProxyError`, `DNSProxySystemResolvers`, `FlowCloser`, `NEUDPFlowIO`, `NETCPFlowIO`, `XPCDNSProxyProvider`, `XPCDNSObservationSink`, two gates | System resolver discovery, NE flow adapters, provider and composition, service channel for six DNS roles | NetworkExtension, SystemConfiguration, PolicyService, DNSResolver | Split into four files by responsibility |
| `filter-platform/DNSProxyCore.swift` | 338 | `DNSUpstream`, `ResolverUpstream`, `DNSProxyStatistics`, `DNSReplyBuilder`, `DNSQueryHandler`, `DNSStreamFrameBuffer`, `DNSBlockGate`, block protocols | Upstream port, wire replies, query pipeline, TCP framing, block gate with cache | PolicyService, DNSResolver | Split into five files by concept |
| `filter-platform/DNSProxyFlows.swift` | 165 | `DNSFlowIO`, `DNSDatagramIO`, `DNSStreamIO`, `DNSProxyLimits`, `DNSAsyncMutex`, `DNSInFlightLimiter`, `DNSFlowActivity`, `DNSProxyEngine` | Flow I/O ports, per-flow tasks, idle watch, limits | Foundation only | One concept, flow lifetime |
| `filter-platform/DNSProxyTelemetry.swift` | 274 | `DNSRouteInfo`, `DNSQueryEvent`, `DNSDescribe`, `DNSTelemetryCollector`, `DNSTelemetrySink`, `DNSTelemetryReporter` | Event model, log text, rolling statistics, log buffer, periodic push | PolicyService, DNSResolver | Mixed: collector aggregates, buffers and counts streaks |
| `filter-platform/DNSProxyRouting.swift` | 116 | `DNSRoutedUpstream`, `DNSActiveProfileSource`, `DNSActiveProfileWatcher` | Per-query route choice, upstream cache, profile polling | PolicyCore, DNSResolver | One concept, applying the routing table |
| `filter-platform/DNSProxyRoutingModel.swift` | 80 | `DNSDomain`, `DNSExceptionRule`, `DNSProfileDNS`, `DNSRouteTarget`, `DNSRoutingTable` | Pure routing policy and its value types | Network, DNSResolver | Keep: the pure policy, move to a pure module |
| `filter-platform/DNSProxySettings.swift` | 210 | `DNSProxySettings`, `DNSProxySettingsError` | Settings values, plist encode, strict plist decode | DNSResolver | One concept, move to a pure module |
| `filter-platform/Package.swift` | 10 | none | One target for all platform sources | five local packages | Split targets (DIP-PLAT-01) |
| `endpoint-security/EndpointSecurityClient.swift` | 44 | `ESProcessLifecycleSource` | `es_new_client`, subscription, mute | EndpointSecurity, ProcessIdentityBoundary | One concept |
| `endpoint-security/ESEventConversion.swift` | 27 | `ESEventConversion` | `es_message_t` to `ProcessLifecycleEvent` copy | EndpointSecurity | One concept |
| `endpoint-security/ProcessLifecycleRelay.swift` | 74 | `ProcessLifecycleSender`, `ProcessLifecycleRelay` | Bounded buffer, loss accounting, batch flush loop | PolicyService | One concept |
| `endpoint-security/ProcessLifecycleSource.swift` | 34 | `ProcessLifecycleSourceError`, `ProcessLifecycleSource`, `FakeProcessLifecycleSource` | Source port, errors, a fake | PolicyService | Move the fake to tests |
| `endpoint-security/XPCLifecycleSender.swift` | 82 | `XPCLifecycleSender` | Pinned XPC client for the lifecycle role | PolicyService | One concept, copy of the shared channel |
| `endpoint-security/EndpointSecurityRuntime.swift` | 27 | `EndpointSecurityRuntime` | Wire source to relay, start and stop order | PolicyService | One concept |
| `endpoint-security/Package.swift` | 15 | none | ES target | four local packages | Keep |
| 11 test files | 2,277 lines | 16 `XCTestCase` classes in 10 files (one file is shared support), 125 tests | See section 4.7 | | See TST findings |

## 3. Responsibility maps of the major types

### 3.1 `FilterDataProvider` ([`FilterDataProvider.swift:87-225`](../../../filter-platform/FilterDataProvider.swift#L87), 139 lines, 8 stored properties)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Start and stop the NE filter, apply `NEFilterSettings` | [`109-120`](../../../filter-platform/FilterDataProvider.swift#L109), [`156-169`](../../../filter-platform/FilterDataProvider.swift#L156) | `stopping` | `NEFilterDataProvider.apply` |
| Connect a bridge, publish it, watch its failure | [`123-144`](../../../filter-platform/FilterDataProvider.swift#L123) | `bridge` | `DecisionBridge`, `makeBridge()` |
| Reconnect back-off | [`145-154`](../../../filter-platform/FilterDataProvider.swift#L145) | `reconnectDelay`, `reconnectScheduled` | `state.asyncAfter` |
| Admit a new flow: cap, duplicate check, expiry timer, pause | [`171-196`](../../../filter-platform/FilterDataProvider.swift#L171) | `pending` | `CapturedFlow`, `decide` |
| Resume a flow with allow or drop, report a drop | [`213-224`](../../../filter-platform/FilterDataProvider.swift#L213) | `pending` | `resumeFlow`, `bridge.report` |
| Forward OS statistics reports | [`198-210`](../../../filter-platform/FilterDataProvider.swift#L198) | none | `bridge.report` |
| Fail-open policy for non-socket flows and unavailable bridge | [`173`](../../../filter-platform/FilterDataProvider.swift#L173), [`186`](../../../filter-platform/FilterDataProvider.swift#L186) | none | `XPCDecisionBridge.serviceUnavailableVerdict` |

**Verdict.** One dispatch queue, `state`, serializes everything, which is correct and easy to reason about. The trouble is that the pending table, the timers and the reconnect state machine have no seam: they cannot run without a real `NEFilterSocketFlow`. **Split:** `FlowDecisionTable` (cap, timers, late-reply rules, stop rule, with a scheduler and a `FlowResumer` port), `BridgeConnection` (connect, publish, failure, back-off as one enum state), and the NE adapter left with `handleNewFlow`, `handle(report)`, `startFilter` and `stopFilter`.

### 3.2 `XPCDecisionBridge` ([`XPCDecisionBridge.swift:13-274`](../../../filter-platform/XPCDecisionBridge.swift#L13), 262 lines, 16 stored properties)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Phase and handshake | [`14`](../../../filter-platform/XPCDecisionBridge.swift#L14), [`71-98`](../../../filter-platform/XPCDecisionBridge.swift#L71) | `phase`, `startup`, `handshakeTimer`, `connection` | `NSXPCConnection`, `PeerCodePin` |
| Evaluate and poll one flow | [`100-112`](../../../filter-platform/XPCDecisionBridge.swift#L100), [`131-146`](../../../filter-platform/XPCDecisionBridge.swift#L131) | `pending` | `ProviderRPC` |
| Timeout rule (deny only if the service answered) | [`149-158`](../../../filter-platform/XPCDecisionBridge.swift#L149) | `Pending.serviceAnswered` | `sendReport` |
| Report ordering, coalescing, retirement | [`167-205`](../../../filter-platform/XPCDecisionBridge.swift#L167) | `active` | `ProviderRPC.report` |
| Failure and teardown | [`211-226`](../../../filter-platform/XPCDecisionBridge.swift#L211) | `failureHandler` | provider |
| Validate OS facts into an envelope | [`244-273`](../../../filter-platform/XPCDecisionBridge.swift#L244) | none | `ProviderFlowEnvelope` |

**Verdict.** One role (filter decisions) and a real phase enum. It is long because three small machines share the queue: the decision machine, the report machine and the connection. The envelope validation is pure and static and could move next to `CapturedFlow`. The class is **one concept** and stays whole. What leaves it is the generic pinned-channel part (DIP-PLAT-02).

### 3.3 `XPCDNSObservationSink` ([`DNSProxyProvider.swift:256-365`](../../../filter-platform/DNSProxyProvider.swift#L256) plus extensions to line 497, about 225 lines, 10 stored properties)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Connection, handshake, reconnect pause | [`336-364`](../../../filter-platform/DNSProxyProvider.swift#L336) | `connection`, `readyConnection`, `handshaking`, `nextAttempt`, `invalidated` | `NSXPCConnection` |
| DNS attribution (`observeDNS`) | [`293-316`](../../../filter-platform/DNSProxyProvider.swift#L293) | none | `DNSObservationEnvelope` |
| Active profile poll | [`379-401`](../../../filter-platform/DNSProxyProvider.swift#L379) | none | `ActiveDNSProfileReply` |
| Stored proxy settings fetch | [`403-426`](../../../filter-platform/DNSProxyProvider.swift#L403) | none | `[String: Any]` |
| Telemetry push (metrics and log) | [`440-476`](../../../filter-platform/DNSProxyProvider.swift#L440) | none | `DNSMetricsReport`, `DNSLogBatch` |
| Block decisions | [`480-497`](../../../filter-platform/DNSProxyProvider.swift#L480) | none | `DNSBlockRequest` |

**Verdict.** One shared connection and six request kinds. Three of the six repeat the same 9-line continuation block ([`389-397`](../../../filter-platform/DNSProxyProvider.swift#L389), [`413-421`](../../../filter-platform/DNSProxyProvider.swift#L413), [`464-472`](../../../filter-platform/DNSProxyProvider.swift#L464)) although `providerCall` at line 457 already does it. **Split:** the shared channel (DIP-PLAT-02) plus one small client per role, each conforming to one port (`DNSObservationSink`, `DNSActiveProfileSource`, `DNSTelemetrySink`, `DNSBlockChecking`, and a settings fetcher).

### 3.4 `XPCDNSProxyProvider` ([`DNSProxyProvider.swift:152-247`](../../../filter-platform/DNSProxyProvider.swift#L152), 96 lines)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Fetch stored settings with retry | [`165-185`](../../../filter-platform/DNSProxyProvider.swift#L165) | none (an unowned `Task`) | `XPCDNSObservationSink`, `Task.sleep` |
| Build the whole object graph | [`188-220`](../../../filter-platform/DNSProxyProvider.swift#L188) | `engine`, `sink`, `router`, `watcher`, `reporter` | router, collector, reporter, blocker, handler, engine |
| Stop | [`222-230`](../../../filter-platform/DNSProxyProvider.swift#L222) | same | engine, sink |
| Route a new NE flow | [`232-240`](../../../filter-platform/DNSProxyProvider.swift#L232) | none | `DNSProxySystemResolvers`, `DNSProxyEngine` |

**Verdict.** This is the extension's composition root, which is acceptable in principle (FR-30: one per process), but it sits inside a provider method together with settings retry and a test hook. **Split:** a `DNSProxyComposition` function that takes settings and a channel and returns the graph, tested without NetworkExtension, and a provider that only starts and stops it.

### 3.5 `DNSQueryHandler` ([`DNSProxyCore.swift:160-284`](../../../filter-platform/DNSProxyCore.swift#L160), 125 lines)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Telemetry wrapper (begin, time, end) | [`177-188`](../../../filter-platform/DNSProxyCore.swift#L177) | none | `DNSTelemetryRecording` |
| Validate a query (FORMERR, NOTIMP, REFUSED) | [`190-205`](../../../filter-platform/DNSProxyCore.swift#L190) | `trace` (inout) | `DNSWireParser`, `DNSValidation` |
| Ask the service about blocking, answer locally | [`207-219`](../../../filter-platform/DNSProxyCore.swift#L207) | `trace` | `DNSBlockGate`, `DNSReplyBuilder` |
| Forward and classify failure | [`221-239`](../../../filter-platform/DNSProxyCore.swift#L221) | `trace` | `DNSUpstream`, `DNSDescribe` |
| Truncate for UDP | [`241-254`](../../../filter-platform/DNSProxyCore.swift#L241) | `trace` | `DNSReplyBuilder` |
| Attribution with a deadline | [`267-283`](../../../filter-platform/DNSProxyCore.swift#L267) | none | `DNSObservationSink`, `Task.sleep` |

**Verdict.** A pipeline of five stages that share one inout `trace`. Every stage is already a clearly separated block, so this is **split planned** at the stage boundaries (CC-PLAT-02), not because of length.

### 3.6 `DNSTelemetryCollector` ([`DNSProxyTelemetry.swift:112-272`](../../../filter-platform/DNSProxyTelemetry.swift#L112), 161 lines, 10 stored properties)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Running count | [`151-153`](../../../filter-platform/DNSProxyTelemetry.swift#L151) | `running` | handler |
| Record events in a 20,000-entry window | [`164-170`](../../../filter-platform/DNSProxyTelemetry.swift#L164) | `records` | `DNSQueryEvent` |
| Per-role lifetime and streaks | [`171-181`](../../../filter-platform/DNSProxyTelemetry.swift#L171) | `lifetime`, `configured` | `DNSResolverRole` |
| Log buffer, on demand | [`182-190`](../../../filter-platform/DNSProxyTelemetry.swift#L182), [`198-206`](../../../filter-platform/DNSProxyTelemetry.swift#L198) | `pending`, `logging`, `droppedLogRecords` | `DNSLogRecord` |
| Snapshot aggregation (summary and three cards) | [`210-271`](../../../filter-platform/DNSProxyTelemetry.swift#L210) | none | `DNSMetricsReport` |

**Verdict.** The aggregation is a pure function of `records`, `lifetime`, `configured`, `running`, `created` and `now`, but it runs inside the lock and is only reachable through the collector. **Split:** `DNSMetricsAggregator.report(records:lifetime:...) -> DNSMetricsReport` (pure) and a collector that only stores.

## 4. Findings

### 4.1 Single responsibility

#### SRP-PLAT-01 `FilterDataProvider` mixes the NE adapter with the decision table, timers, reconnect and fail-open policy
- **Severity:** High
- **Rules:** FR-02, FR-03, FR-05, FR-32, FR-49
- **Where:** [`FilterDataProvider.swift:87-225`](../../../filter-platform/FilterDataProvider.swift#L87)
- **Evidence:** the same class declares `pending: [UUID: Pending]` ([`:94`](../../../filter-platform/FilterDataProvider.swift#L94)), the 256 cap ([`:96`](../../../filter-platform/FilterDataProvider.swift#L96)), the back-off ([`:98-100`](../../../filter-platform/FilterDataProvider.swift#L98)), the expiry timers (`captured.transport == .tcp ? 30 : 8`, [`:183`](../../../filter-platform/FilterDataProvider.swift#L183)) and calls `resumeFlow(entry.flow, with: result)` ([`:220`](../../../filter-platform/FilterDataProvider.swift#L220)). The connection lifecycle is the three variables `bridge`, `stopping` and `reconnectScheduled`, which encode four states (idle, connecting, connected, backing off) without naming them.
- **Why it matters:** the rules that decide whether a paused connection is allowed, dropped or left hanging (late reply, duplicate reply, stop during pause, cap reached, timer fires first) cannot be exercised without an `NEFilterSocketFlow`, which the SDK does not let a test construct. That is why 0 tests reference the type.
- **Fix direction:** a `FlowDecisionTable` that takes a scheduler and a `FlowResumer` port and returns decisions as values, a `BridgeConnection` state enum (`idle`, `connecting`, `connected`, `backoff(delay)`), and an NE adapter that only converts flows and calls both.

#### SRP-PLAT-02 `XPCDNSObservationSink` is six XPC clients in one class
- **Severity:** Medium
- **Rules:** FR-02, FR-04, FR-11
- **Where:** [`DNSProxyProvider.swift:256-497`](../../../filter-platform/DNSProxyProvider.swift#L256)
- **Evidence:** it conforms to `DNSObservationSink`, `DNSActiveProfileSource`, `DNSTelemetrySink` and `DNSBlockChecking` and also exposes `storedProxySettings()`. Three methods repeat the same `withCheckedContinuation` plus `ProfileReplyGate` plus `asyncAfter` block ([`:389-397`](../../../filter-platform/DNSProxyProvider.swift#L389), [`:413-421`](../../../filter-platform/DNSProxyProvider.swift#L413), [`:464-472`](../../../filter-platform/DNSProxyProvider.swift#L464)). Timeouts are `requestTimeout` (0.2), `profileTimeout` (derived), `blockRequestTimeout` (0.15), each spelled in a different place.
- **Why it matters:** a change to the handshake or to the deadline rule must be made in three blocks. A bug fixed in `providerCall` is not fixed in the two copies.
- **Fix direction:** one `PinnedXPCChannel` (DIP-PLAT-02) with one `call` method, and four thin role clients that each own their payload encoding and their ack decoding.

#### SRP-PLAT-03 `DNSProxyCore.swift` holds five concepts
- **Severity:** Medium
- **Rules:** FR-11
- **Where:** [`DNSProxyCore.swift:10-415`](../../../filter-platform/DNSProxyCore.swift#L10)
- **Evidence:** upstream port and `ResolverUpstream` ([`:10-37`](../../../filter-platform/DNSProxyCore.swift#L10)), statistics ([`:52-65`](../../../filter-platform/DNSProxyCore.swift#L52)), `DNSReplyBuilder` wire bytes ([`:73-139`](../../../filter-platform/DNSProxyCore.swift#L73)), `DNSQueryHandler` ([`:160-284`](../../../filter-platform/DNSProxyCore.swift#L160)), `DNSStreamFrameBuffer` ([`:288-311`](../../../filter-platform/DNSProxyCore.swift#L288)) and `DNSBlockGate` with its cache and in-flight table ([`:337-415`](../../../filter-platform/DNSProxyCore.swift#L337)).
- **Why it matters:** the file is under the size threshold (338 code lines), so this is a cohesion finding. The parts change for different reasons (wire format, pipeline order, cache policy) and `DNSBlockGate` and `DNSReplyBuilder` are tested on their own.
- **Fix direction:** one file per concept: `DNSReplyBuilder`, `DNSStreamFrameBuffer`, `DNSQueryHandler` (with `DNSQueryTrace`), `DNSBlockGate`, and `DNSUpstream` with `ResolverUpstream`.

#### SRP-PLAT-04 `XPCDNSProxyProvider.start` builds the whole graph and `startProxy` runs settings retry
- **Severity:** Medium
- **Rules:** FR-01, FR-30, FR-39
- **Where:** [`DNSProxyProvider.swift:165-220`](../../../filter-platform/DNSProxyProvider.swift#L165)
- **Evidence:** `start(options:)` creates the router, collector, reporter, block gate, handler, limits, profile source and watcher in 30 lines, then stores five of them under the lock. `startProxy` waits up to 15 attempts of one second for the service (`settingsAttempts = 15`) inside a `Task` that nothing owns.
- **Why it matters:** the wiring cannot be tested without calling the `NEDNSProxyProvider` entry points, and the retry loop is the source of BUG-PLAT-04.
- **Fix direction:** `DNSProxyComposition.make(settings:channel:system:)` returning the graph, a `SettingsFetcher` with an injected sleeper, and a provider that owns one start task and cancels it in `stopProxy`.

#### SRP-PLAT-05 `DNSProxyProvider.swift` holds four concepts
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`DNSProxyProvider.swift:14-497`](../../../filter-platform/DNSProxyProvider.swift#L14)
- **Evidence:** system resolver discovery with SystemConfiguration ([`:18-59`](../../../filter-platform/DNSProxyProvider.swift#L18)), NE flow adapters ([`:63-143`](../../../filter-platform/DNSProxyProvider.swift#L63)), the provider ([`:145-247`](../../../filter-platform/DNSProxyProvider.swift#L145)) and the service channel ([`:249-497`](../../../filter-platform/DNSProxyProvider.swift#L249)). It is 398 code lines, two under the review threshold.
- **Why it matters:** the SystemConfiguration code and the NE flow adapters are platform adapters with no relation to the XPC channel.
- **Fix direction:** `DNSProxySystemResolvers.swift`, `NEDNSFlowIO.swift`, `XPCDNSProxyProvider.swift` and the channel files from SRP-PLAT-02.

#### SRP-PLAT-06 `DNSTelemetryCollector` records, aggregates and buffers in one lock
- **Severity:** Low
- **Rules:** FR-02, FR-03
- **Where:** [`DNSProxyTelemetry.swift:112-272`](../../../filter-platform/DNSProxyTelemetry.swift#L112)
- **Evidence:** `report` filters 20,000 records and builds the summary and three resolver cards under `lock.withLock` ([`:213-270`](../../../filter-platform/DNSProxyTelemetry.swift#L213)) every two seconds. The nested `card` function ([`:241-268`](../../../filter-platform/DNSProxyTelemetry.swift#L241)) reads `lifetime` and `configured` directly.
- **Why it matters:** the aggregation is the part with the logic (streaks, failure classes, secondary counts) and it can only be tested through the collector. The lock is held for the whole aggregation, which blocks `queryEnded` on every DNS query.
- **Fix direction:** copy the window under the lock, then aggregate in a pure `DNSMetricsAggregator` outside it.

### 4.2 Open/closed

#### OCP-PLAT-01 Two `default:` branches over app enums hide new cases
- **Severity:** Low
- **Rules:** FR-13
- **Where:** [`DNSProxyTelemetry.swift:195`](../../../filter-platform/DNSProxyTelemetry.swift#L195), [`DNSProxyTelemetry.swift:249-253`](../../../filter-platform/DNSProxyTelemetry.swift#L249)
- **Evidence:** `switch reason { case .exception?: return "exception"; case .profile?: return "profile"; default: return "base" }` over `DNSRouteReason?`. The `card` switch over `DNSLogOutcome` ends in `default: metrics.completionCount += 1; metrics.successCount += 1`.
- **Why it matters:** a new outcome (for example `.blocked`, which is not a resolver success) would count as a success on a resolver card without a compiler warning. Of the 15 `default:` in `filter-platform/`, 3 are dictionary subscripts and 10 of the 12 switch defaults are over external values (NE enums, strings, integers, resolver types) and fine.
- **Fix direction:** list the cases. Map the `DNSLogOutcome` cases to success, failure and ignored once, in `DNSMetricsAggregator`.

#### OCP-PLAT-02 Each setting key is written in three places
- **Severity:** Low
- **Rules:** FR-14, FR-23, FR-40
- **Where:** [`DNSProxySettings.swift:59-63`](../../../filter-platform/DNSProxySettings.swift#L59), [`:73-109`](../../../filter-platform/DNSProxySettings.swift#L73), [`:133-212`](../../../filter-platform/DNSProxySettings.swift#L133)
- **Evidence:** `topKeys`, `endpointKeys` and `exceptionKeys` list the names, `dictionary()` writes them as literals, and `init(dictionary:)` reads them as literals. `"secondaryDelayMilliseconds"` appears three times and `"spkiSHA256"` three times.
- **Why it matters:** the format is a persisted contract shared between the app, the service and the extension. A typo in one site fails either silently (an encode key the decoder never reads, if it also appears in `topKeys`) or at start (the strict decoder rejects it).
- **Fix direction:** a `Codable` settings document with `PropertyListEncoder`, so the key list is the property list, with a golden fixture for schema 1.

### 4.3 Liskov substitution

None found. Checked: the contracts of `DNSUpstream`, `DNSFlowIO` (`close` idempotent, completes a pending read), `DNSDatagramIO`, `DNSStreamIO`, `DNSObservationSink`, `DNSBlockChecking`, `DNSTelemetrySink`, `DNSActiveProfileSource`, `ProcessLifecycleSource`, `ProcessLifecycleSender` and `DecisionBridge` against their conformers. The handler re-validates the upstream response ([`DNSProxyCore.swift:233`](../../../filter-platform/DNSProxyCore.swift#L233)), `FlowCloser` makes `close` idempotent for both NE adapters ([`DNSProxyProvider.swift:63-67`](../../../filter-platform/DNSProxyProvider.swift#L63)), and the watcher keeps the last profile when a source throws. The missing contract suites are a test finding (TST-PLAT-04).

### 4.4 Interface segregation

#### ISP-PLAT-01 One `ProviderRPC` with 11 requirements serves three different clients
- **Severity:** Medium
- **Rules:** FR-26
- **Where:** [`policy-service/Sources/PolicyService/ProviderIPC.swift:38`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L38), used at [`XPCDecisionBridge.swift:81`](../../../filter-platform/XPCDecisionBridge.swift#L81) and [`DNSProxyProvider.swift:353`](../../../filter-platform/DNSProxyProvider.swift#L353)
- **Evidence:** `ready`, `report`, `evaluate`, `poll`, `retire` (filter decisions), then `observeDNS`, `activeDNSProfile`, `sendDNSMetrics`, `sendDNSLogEntries`, `dnsProxySettings`, `dnsBlockDecisions` (DNS). The filter bridge uses 5, the DNS sink uses 7 (including `ready`), and each one builds `NSXPCInterface(with: ProviderRPC.self)` for the whole protocol.
- **Why it matters:** the daemon cannot give the DNS extension and the filter extension different capabilities at the interface level. Both get every method and the daemon must check the role in each. The filter bridge also cannot be faked without a conformer for all 11.
- **Fix direction:** `FilterDecisionRPC` and `DNSProxyRPC`, each extending a one-method `ReadyRPC`. This belongs to the service owner (see section 7, step 6).

### 4.5 Dependency inversion

#### DIP-PLAT-01 Pure DNS logic shares a module with NetworkExtension and is compiled into the app by file path
- **Severity:** Medium
- **Rules:** FR-32, FR-34, FR-35
- **Where:** [`filter-platform/Package.swift:8`](../../../filter-platform/Package.swift#L8), `deployment/project.json:43,46,184,193` (generated, not tracked), [`deployment/generate.py:61-62`](../../../deployment/generate.py#L61)
- **Evidence:** one target `FilterPlatform` lists nine files. `DNSProxySettings.swift` and `DNSProxyRoutingModel.swift` say in their header comments that they must stay free of NetworkExtension because the host app compiles them, and the app target lists them as plain sources. The filter extension target lists nine files again, from the same folder.
- **Why it matters:** nothing enforces the "no NetworkExtension" promise. The app and the extension each compile their own copy of the same types, so a mismatch between the two builds is possible. Tests use `@testable` to reach internals because there is no public surface.
- **Fix direction:** a pure `DNSProxyCore` target (settings, routing model, routing, handler, flows, frame buffer, block gate, telemetry, aggregator) with no NetworkExtension import, depended on by the app and the extension, and a `FilterPlatform` target holding only NE adapters and XPC transports.

#### DIP-PLAT-02 The pinned XPC client exists three times
- **Severity:** Medium
- **Rules:** FR-04, FR-30
- **Where:** [`XPCDecisionBridge.swift:55-98`](../../../filter-platform/XPCDecisionBridge.swift#L55), [`DNSProxyProvider.swift:256-365`](../../../filter-platform/DNSProxyProvider.swift#L256), [`XPCLifecycleSender.swift:7-92`](../../../endpoint-security/XPCLifecycleSender.swift#L7)
- **Evidence:** the same character-class check on the Mach service name appears at `XPCDecisionBridge.swift:56`, `DNSProxyProvider.swift:272` and `XPCLifecycleSender.swift:21`. The three Info.plist keys are read in [`XPCDecisionBridge.swift:282-284`](../../../filter-platform/XPCDecisionBridge.swift#L282), [`DNSProxyProvider.swift:282-284`](../../../filter-platform/DNSProxyProvider.swift#L282) and [`XPCLifecycleSender.swift:31-33`](../../../endpoint-security/XPCLifecycleSender.swift#L31). `activeConnection`, `drop` and `finishHandshake` in the DNS sink and the sender are line for line the same except that the sender has no `handshaking` flag.
- **Why it matters:** the code-signing pin and the "send nothing before `ready`" rule are the extension's trust boundary. Three copies mean three places to fix a flaw, and the copies have already diverged (two handshakes can run at once in the sender if a second caller is added).
- **Fix direction:** one `PinnedXPCChannel` (service name validation, bundle metadata reader, pin, `ready` handshake, deadline, one-shot reply gate) in the pure-transport target. The three clients keep only their payload types.

#### DIP-PLAT-03 The "no decision" policy is not a named value and is repeated in nine places
- **Severity:** High
- **Rules:** FR-03, FR-04
- **Where:** [`XPCDecisionBridge.swift:26`](../../../filter-platform/XPCDecisionBridge.swift#L26), [`:104`](../../../filter-platform/XPCDecisionBridge.swift#L104), [`:134`](../../../filter-platform/XPCDecisionBridge.swift#L134), [`:151`](../../../filter-platform/XPCDecisionBridge.swift#L151), [`:221`](../../../filter-platform/XPCDecisionBridge.swift#L221), [`FilterDataProvider.swift:138`](../../../filter-platform/FilterDataProvider.swift#L138), [`:173`](../../../filter-platform/FilterDataProvider.swift#L173), [`:179`](../../../filter-platform/FilterDataProvider.swift#L179), [`:186`](../../../filter-platform/FilterDataProvider.swift#L186)
- **Evidence:** `static let serviceUnavailableVerdict = BridgeVerdict.allow` is used by the bridge, but the provider writes `return .allow()` for a non-socket flow and for a rejected admission, and `self.finish(id, verdict: .allow, ...)` after a bridge failure. The admission guard is `guard !stopping, bridge != nil, pending.count < maximumPending, pending[captured.id] == nil else { return false }` and `false` means allow ([`:176-177`](../../../filter-platform/FilterDataProvider.swift#L176)).
- **Why it matters:** the situations that end in allow are: no bridge yet, bridge failed, 256 flows pending, 10,000 tracked, a flow that cannot be turned into an envelope, an encode failure, a malformed reply, a transport error and a silent service. Of these, "256 pending" is reachable by an ordinary process: in alert mode every unknown connection stays paused until the user answers (up to 29 seconds for TCP), so a process that opens 256 connections to distinct hosts makes every later flow from every process allowed without a decision. That follows from the fail-open choice and is not a coding mistake, but it is a security property that nobody can read in one place or test.
- **Fix direction:** one `AvailabilityPolicy` value (per situation: allow, deny, or ask the service) owned by the service or `PolicyCore`, passed to the table and the bridge, with a table-driven test of every situation. Count overload separately and report it to the service so it can show it. Decide in that policy whether overload should stay allow.

#### DIP-PLAT-04 A test double ships in the Endpoint Security extension **(ES)**
- **Severity:** Low
- **Rules:** FR-36, FR-47, FR-19
- **Where:** [`ProcessLifecycleSource.swift:27-47`](../../../endpoint-security/ProcessLifecycleSource.swift#L27)
- **Evidence:** `final class FakeProcessLifecycleSource: ProcessLifecycleSource, @unchecked Sendable` with `emit(_:)` is in a production source list ([`endpoint-security/Package.swift:14`](../../../endpoint-security/Package.swift#L14)) and compiled into the extension target.
- **Why it matters:** test code in the shipped binary, and its `startCount` and `stopCount` are `private(set) var` that tests read without the lock.
- **Fix direction:** move it to the test target with the other fakes and give `ProcessLifecycleSource` a contract suite that runs the fake and, where the entitlement exists, the real source.

#### DIP-PLAT-05 Default arguments build I/O and one mutable global hook exists
- **Severity:** Medium
- **Rules:** FR-30, FR-31, FR-24, FR-47
- **Where:** [`DNSProxyCore.swift:29`](../../../filter-platform/DNSProxyCore.swift#L29), [`DNSProxyProvider.swift:163`](../../../filter-platform/DNSProxyProvider.swift#L163), [`:211`](../../../filter-platform/DNSProxyProvider.swift#L211), [`:246`](../../../filter-platform/DNSProxyProvider.swift#L246)
- **Evidence:** `transport: any DNSExchangeTransport = NetworkDNSTransport()` constructs the live network transport as a default argument. `nonisolated(unsafe) static var activeProfileSourceFactory` is read at line 211 and set nowhere in the repository (0 matches in `app`, `deployment`, tests). `func applyActiveProfile(_:)` has 0 callers. `fromBundle(_ bundle: Bundle = .main)` reads a process global.
- **Why it matters:** a caller that forgets the argument gets a live socket. The hook and the unused method are dead code that looks like an extension point.
- **Fix direction:** pass the transport from the composition function, delete the hook and `applyActiveProfile`, and give the bundle reader a metadata value instead of `Bundle`.

### 4.6 Clean code

#### CC-PLAT-01 All 24 `@unchecked Sendable` are guarded, none is allow-listed, and the compiler checks none of them
- **Severity:** Medium
- **Rules:** FR-24, FR-31
- **Where:** 18 in `filter-platform/`, 6 in `endpoint-security/`, 1 `nonisolated(unsafe)` ([`DNSProxyProvider.swift:163`](../../../filter-platform/DNSProxyProvider.swift#L163))
- **Evidence:** audit of each site:

| Type | Guard | Verdict |
|---|---|---|
| `XPCDecisionBridge` ([`:13`](../../../filter-platform/XPCDecisionBridge.swift#L13)) | serial queue owns every mutable field | guarded |
| `DNSProxyStatistics`, `DNSFlowActivity`, `FlowCloser`, `Once`, `ReplyGate`, `ProfileReplyGate`, `Gate` (ES) | one `NSLock` around every access | guarded |
| `DNSBlockGate`, `DNSTelemetryCollector`, `DNSRoutedUpstream`, `DNSProxyEngine`, `XPCDNSObservationSink`, `XPCDNSProxyProvider`, `XPCLifecycleSender`, `ProcessLifecycleRelay`, `EndpointSecurityRuntime`, `ESProcessLifecycleSource` | `NSLock` around all mutable fields | guarded |
| `DNSTelemetryReporter`, `DNSActiveProfileWatcher` | lock guards only `task`, the rest is `let` | guarded |
| `NEUDPFlowIO`, `NETCPFlowIO`, `NEUDPFlowIO.Peer` | `let` references to NE objects, no lock | unguarded by design, relies on NE thread safety |
| `FakeProcessLifecycleSource` | lock, but `startCount` and `stopCount` read unlocked | guarded except two readers |

  `DNSBlockGate.requests` is `private(set) var` and readable without the lock. The package manifests use `swiftLanguageModes: [.v5]` and the filter target sets `SWIFT_VERSION` 5.0 ([`deployment/generate.py:62`](../../../deployment/generate.py#L62)), so the compiler does not verify the annotations.
- **Why it matters:** no site is wrong today, but four classes (`Once`, `ReplyGate`, `ProfileReplyGate`, `Gate`) are the same one-shot continuation holder and the remaining ones are the same lock-wrapped state. The next unchecked type will not be reviewed.
- **Fix direction:** one primitives file with `OneShot<T>` and `Locked<State>`, the only place with `@unchecked Sendable`, and Swift 6 mode for the pure target.

#### CC-PLAT-02 Three functions over 40 lines, nesting of 6 and a 12-parameter initializer
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** [`DNSProxySettings.swift:133-212`](../../../filter-platform/DNSProxySettings.swift#L133) (79 lines), [`DNSProxyCore.swift:190-259`](../../../filter-platform/DNSProxyCore.swift#L190) (65), [`DNSProxyTelemetry.swift:210-271`](../../../filter-platform/DNSProxyTelemetry.swift#L210) (61), nesting at [`DNSProxyFlows.swift:124-154`](../../../filter-platform/DNSProxyFlows.swift#L124), [`:158-195`](../../../filter-platform/DNSProxyFlows.swift#L158), [`FilterDataProvider.swift:123-144`](../../../filter-platform/FilterDataProvider.swift#L123), parameters at [`FilterDataProvider.swift:27`](../../../filter-platform/FilterDataProvider.swift#L27)
- **Evidence:** `runDatagram` reaches function, `withTaskCancellationHandler`, `withTaskGroup`, `while`, `for`, `group.addTask` (6 levels). `connectBridge` reaches `start`, `state.async`, `setFailureHandler`, `state.async`, `for` (6). `CapturedFlow.init` takes 12 parameters, `DNSQueryHandler.init` 7.
- **Why it matters:** the three long functions each hold separable sections (see the appendix). The nesting hides the cancellation path of each flow.
- **Fix direction:** see the appendix for the three functions. Extract the per-datagram and per-frame task bodies from the flow loops. Group the OS facts of `CapturedFlow` into two small values (socket facts and token pair) so the initializer takes four parameters.

#### CC-PLAT-03 82 production lines are over 160 characters
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** `filter-platform/` 72 lines (161 including tests), `endpoint-security/` 10 (16 including tests). Per file in `filter-platform/`: `DNSProxyCore.swift` 18, `DNSProxyProvider.swift` 15, `DNSProxyTelemetry.swift` 14, `XPCDecisionBridge.swift` 8, `DNSProxySettings.swift` 6, `DNSProxyRoutingModel.swift` 4, `Package.swift` 3, `DNSProxyRouting.swift` 2, `FilterDataProvider.swift` 1, `DNSProxyFlows.swift` 1
- **Evidence:** worst lines are [`filter-platform/Package.swift:8`](../../../filter-platform/Package.swift#L8) (649), [`filter-platform/Package.swift:9`](../../../filter-platform/Package.swift#L9) (356), [`FilterDataProvider.swift:27`](../../../filter-platform/FilterDataProvider.swift#L27) (306), [`endpoint-security/Package.swift:17`](../../../endpoint-security/Package.swift#L17) (228), [`XPCDecisionBridge.swift:56`](../../../filter-platform/XPCDecisionBridge.swift#L56) (219), [`DNSProxyTelemetry.swift:65`](../../../filter-platform/DNSProxyTelemetry.swift#L65) (211), [`DNSProxyCore.swift:239`](../../../filter-platform/DNSProxyCore.swift#L239) (210). Another 221 production lines are between 120 and 160 characters.
- **Why it matters:** the density hides logic. The guard at `XPCDecisionBridge.swift:102-104` has seven conditions on three lines of 160 to 190 characters, and three of them silently turn a failure into allow.
- **Fix direction:** wrap at 160, one condition per line in guards, and use named locals for the validation steps.

#### CC-PLAT-04 33 `try?`, three of them turn a decision failure into allow without a log
- **Severity:** Medium
- **Rules:** FR-38, FR-37
- **Where:** `filter-platform/` 30 lines (31 occurrences), `endpoint-security/` 3. Decision path: [`XPCDecisionBridge.swift:104`](../../../filter-platform/XPCDecisionBridge.swift#L104), [`:134`](../../../filter-platform/XPCDecisionBridge.swift#L134), [`:190`](../../../filter-platform/XPCDecisionBridge.swift#L190)
- **Evidence:** `let reply = try? Self.interpret(data, flowID: id)` followed by `else { finish(id, verdict: Self.serviceUnavailableVerdict); return }`. Breakdown of the 30 in `filter-platform/`: 6 `Task.sleep` (3 in loops that check cancellation, 3 that do not), 11 JSON encode and decode on XPC paths, 5 resolver endpoint constructions, 1 system resolver fallback, 3 DNS parse or validation, 2 flow writes, 2 in the settings fetch and bundle read. The 3 in `endpoint-security/` are the audit token, the payload encode and the relay sleep.
- **Why it matters:** when the service sends a reply the bridge cannot decode (a version mismatch after an update), every flow silently becomes allow and nothing is logged. FR-38 allows `try?` only for cancellable sleeps or with a same-line reason.
- **Fix direction:** `do/catch` with one log line per decision-path failure (rate limited), a typed `BridgeFailure` reason counted in the bridge statistics, and a comment on each remaining harmless `try?`.

#### CC-PLAT-05 Ten `Date()` sites and an uninjected uptime clock
- **Severity:** Low
- **Rules:** FR-33
- **Where:** [`FilterDataProvider.swift:27,56,205,223`](../../../filter-platform/FilterDataProvider.swift#L27), [`XPCDecisionBridge.swift:155`](../../../filter-platform/XPCDecisionBridge.swift#L155), [`DNSProxyProvider.swift:346,361`](../../../filter-platform/DNSProxyProvider.swift#L346), [`DNSProxyCore.swift:181,355`](../../../filter-platform/DNSProxyCore.swift#L181), [`DNSProxyTelemetry.swift:137`](../../../filter-platform/DNSProxyTelemetry.swift#L137); `DispatchTime.now()` at [`DNSProxyFlows.swift:59-63`](../../../filter-platform/DNSProxyFlows.swift#L59) and [`DNSProxyCore.swift:181-183`](../../../filter-platform/DNSProxyCore.swift#L181)
- **Evidence:** two of the ten are the default of an injected clock (`DNSBlockGate`, `DNSTelemetryCollector`), which is the live clock and is allowed. `XPCDNSObservationSink` decides its reconnect pause with `Date() >= nextAttempt`, `DNSFlowActivity` decides idle close with real uptime.
- **Why it matters:** the idle timeout, the reconnect pause and the bridge timers can only be tested by waiting (TST-PLAT-02).
- **Fix direction:** a `Clock` and a `Scheduler` passed into the table, the sink, the activity tracker and the handler.

#### CC-PLAT-06 Six `Task.sleep` sites and four tasks nobody owns
- **Severity:** Medium
- **Rules:** FR-39
- **Where:** [`DNSProxyProvider.swift:173-184`](../../../filter-platform/DNSProxyProvider.swift#L173), [`DNSProxyCore.swift:277`](../../../filter-platform/DNSProxyCore.swift#L277), [`:390-391`](../../../filter-platform/DNSProxyCore.swift#L390), [`DNSProxyFlows.swift:113-119`](../../../filter-platform/DNSProxyFlows.swift#L113), [`DNSProxyRouting.swift:144-149`](../../../filter-platform/DNSProxyRouting.swift#L144), [`DNSProxyTelemetry.swift:309-314`](../../../filter-platform/DNSProxyTelemetry.swift#L309), [`ProcessLifecycleRelay.swift:81-86`](../../../endpoint-security/ProcessLifecycleRelay.swift#L81)
- **Evidence:** the three loops (watcher, reporter, relay) and the idle watcher are owned and cancelled, and each checks cancellation at the loop head. The exceptions: the `Task` in `startProxy` ([`:173`](../../../filter-platform/DNSProxyProvider.swift#L173)) is owned by nobody and sleeps in a 15-attempt loop waiting for another process, the two timers in `DNSBlockGate` ([`:390`](../../../filter-platform/DNSProxyCore.swift#L390)) and `observe` ([`:277`](../../../filter-platform/DNSProxyCore.swift#L277)) race a deadline against a reply with `try? Task.sleep` and no cancellation check, `stopProxy` starts a fire-and-forget `Task` for teardown ([`:225`](../../../filter-platform/DNSProxyProvider.swift#L225)), and `DNSBlockGate.lookup` starts a `Task` ([`:370`](../../../filter-platform/DNSProxyCore.swift#L370)) stored only in `inflight`. Of the 13 `Task {` in `filter-platform/`, the engine sessions, the idle watcher, the watcher and the reporter loops are owned.
- **Why it matters:** BUG-PLAT-01 and BUG-PLAT-04 come from exactly these two shapes.
- **Fix direction:** one `withDeadline(_:operation:)` primitive for "answer or give up", one owned start task in the provider, and a service-ready notification or one await on the channel instead of a poll.

#### CC-PLAT-07 Literal durations, caps and sizes in logic, and the 30/8 limit is written twice
- **Severity:** Medium
- **Rules:** FR-43, FR-40
- **Where:** [`FilterDataProvider.swift:183`](../../../filter-platform/FilterDataProvider.swift#L183) against [`XPCDecisionBridge.swift:55,62,68`](../../../filter-platform/XPCDecisionBridge.swift#L55)
- **Evidence:** the provider hard-codes `captured.transport == .tcp ? 30 : 8`. The bridge defaults are `udpDuration: 7, tcpDuration: 29` and its validation requires `udpDuration < 8, tcpDuration < 30`. Both encode Apple's 10-second UDP pause limit and a margin, with no shared constant. More literals: `maximumPending = 256` in both the provider ([`:96`](../../../filter-platform/FilterDataProvider.swift#L96)) and the bridge ([`:53`](../../../filter-platform/XPCDecisionBridge.swift#L53)), `10_000` ([`:40`](../../../filter-platform/XPCDecisionBridge.swift#L40)), payload caps `65_536`, `262_144`, `524_288`, `1_048_576` (six sites), reconnect `2` and `30`, retirement `2`, and the setting ranges `(0...60_000)`, `(200...30_000)`, `(512...4096)` in `init(dictionary:)`.
- **Why it matters:** if one limit changes and the other does not, the provider's allow timer (30) can fire before the bridge's deny timer (29) or after it by the wrong margin, and the unanswered-alert rule flips.
- **Fix direction:** a `FilterTimeouts` value with `bridge(for:)` and `provider(for:)` derived from one margin, and named constants with units for the caps and ranges.

#### CC-PLAT-08 27 `[String: Any]` carry the settings and the stored settings fetch
- **Severity:** Low
- **Rules:** FR-28
- **Where:** `DNSProxySettings.swift` 21 sites, `DNSProxyProvider.swift` 6 ([`:52`](../../../filter-platform/DNSProxyProvider.swift#L52), [`:165`](../../../filter-platform/DNSProxyProvider.swift#L165), [`:174`](../../../filter-platform/DNSProxyProvider.swift#L174), [`:188`](../../../filter-platform/DNSProxyProvider.swift#L188), [`:406`](../../../filter-platform/DNSProxyProvider.swift#L406), [`:423`](../../../filter-platform/DNSProxyProvider.swift#L423))
- **Evidence:** `startProxy(options: [String: Any]?...)` and `providerConfiguration` are Apple's property-list boundary, so a dictionary is unavoidable at the edge. The problem is what happens behind it: `storedProxySettings()` returns `[String: Any]` from `JSONSerialization` to `startProxy`, and `DNSProxySettings.init(dictionary:)` hand-parses it (about 80 lines of `as?` checks).
- **Why it matters:** the typed `DNSProxySettings` never crosses the XPC boundary, so two encodings exist (plist with `Data` pins, JSON with base64 pins, [`:112-120`](../../../filter-platform/DNSProxySettings.swift#L112)).
- **Fix direction:** one `Codable` document converted at the two Apple edges only (see OCP-PLAT-02). The XPC reply decodes straight to the typed value.

#### CC-PLAT-09 Strings stand in for errors and user text is produced in the extension
- **Severity:** Low
- **Rules:** FR-37, FR-10, FR-46
- **Where:** [`DNSProxySettings.swift:11`](../../../filter-platform/DNSProxySettings.swift#L11), [`DNSProxyTelemetry.swift:94-108`](../../../filter-platform/DNSProxyTelemetry.swift#L94), [`DNSProxyProvider.swift:97,110,393-394`](../../../filter-platform/DNSProxyProvider.swift#L97)
- **Evidence:** `DNSProxySettingsError.invalid(String)` carries 35 distinct English phrases. `DNSDescribe.failure` returns English sentences (`"resolver timed out"`) that travel to the service as `message` and are shown in the DNS log. `DNSProxyError.invalidBundleConfiguration` is thrown for a malformed datagram read ([`:97`](../../../filter-platform/DNSProxyProvider.swift#L97)). `ProfileReplyGate.finish(nil, "transport")` uses strings as error kinds.
- **Why it matters:** the app cannot translate or test these by kind, and a wrong error type points a reader to the wrong cause.
- **Fix direction:** an `invalid(Field)` enum, a failure kind enum in the log record with the text produced by the app, and a dedicated error for a malformed flow read.

#### CC-PLAT-10 Dead code, stale comments and build artefacts sit in the source folders
- **Severity:** Low
- **Rules:** FR-45, FR-47
- **Where:** [`DNSProxyProvider.swift:163,246`](../../../filter-platform/DNSProxyProvider.swift#L163), [`DNSProxyRouting.swift:116-118`](../../../filter-platform/DNSProxyRouting.swift#L116), [`filter-platform/README.md`](../../../filter-platform/README.md), `filter-platform/Verification/`, `endpoint-security/Verification/`
- **Evidence:** the comment at `DNSProxyRouting.swift:116-118` says "there is no provider-side implementation yet", but `XPCDNSObservationSink` implements `DNSActiveProfileSource` ([`DNSProxyProvider.swift:379`](../../../filter-platform/DNSProxyProvider.swift#L379)). The README says "Missing/unsupported facts deny" and "Denies on failed transport or startup", while the code fails open and reconnects. `filter-platform/Verification/` (16 build and test logs) and `endpoint-security/Verification/` (two) sit in the source folders but are ignored by git (`**/Verification/` in `.gitignore`), so they are local clutter only. `DNSProxyEngine.waitForFlows` and `DNSBlockGate.requestCount` are used only by tests.
- **Why it matters:** the README describes the opposite of the shipped fail mode, which is the most important behaviour of this area.
- **Fix direction:** update the README fail-mode section from the policy (DIP-PLAT-03), delete the dead hook and method, and move logs out of the source tree.

#### CC-PLAT-11 A system DNS lookup runs on every new DNS flow
- **Severity:** Low
- **Rules:** FR-09
- **Where:** [`DNSProxyProvider.swift:232-235`](../../../filter-platform/DNSProxyProvider.swift#L232), [`:51-58`](../../../filter-platform/DNSProxyProvider.swift#L51)
- **Evidence:** `handleNewFlow` calls `currentRouter()?.setSystemResolvers(DNSProxySystemResolvers.current(systemDNSSettings))`, and `current` falls back to `SCDynamicStoreCopyValue` ([`:52`](../../../filter-platform/DNSProxyProvider.swift#L52)) when NE has no settings. In the VM test the NE list "stayed empty for the whole life of the proxy" ([`:42`](../../../filter-platform/DNSProxyProvider.swift#L42)), so the fallback runs per flow.
- **Why it matters:** a dynamic store read on the NE callback thread for every DNS flow, and long-lived UDP flows still use the resolvers from their first query until the next new flow arrives.
- **Fix direction:** a `SystemResolverSource` that observes the dynamic store and holds the current value, read by the router at query time.

#### CC-PLAT-12 Endpoint Security calls ignore results **(ES)**
- **Severity:** Low
- **Rules:** FR-38
- **Where:** [`EndpointSecurityClient.swift:23-26`](../../../endpoint-security/EndpointSecurityClient.swift#L23), [`:38-39`](../../../endpoint-security/EndpointSecurityClient.swift#L38)
- **Evidence:** `if let token = try? AuditProcessIdentity.currentProcessAuditToken() ...` and `_ = es_mute_process(created, &own)`, `_ = es_unsubscribe_all(current)`, `_ = es_delete_client(current)`.
- **Why it matters:** if the mute fails, the extension's own exec and exit events reach the service, which is harmless but unlogged. This code has never run (the header says so), so a silent failure is the most likely first surprise.
- **Fix direction:** log each failed ES call once with the result code.

### 4.7 Tests

#### TST-PLAT-01 The filter provider, the DNS provider and the NE flow adapters have no test
- **Severity:** High
- **Rules:** FR-49, FR-03
- **Where:** [`FilterDataProvider.swift:87-225`](../../../filter-platform/FilterDataProvider.swift#L87), [`DNSProxyProvider.swift:63-247`](../../../filter-platform/DNSProxyProvider.swift#L63)
- **Evidence:** `grep` over `filter-platform/Tests` and `deployment/Tests` finds `FilterDataProvider`, `XPCDNSProxyProvider`, `NEUDPFlowIO`, `NETCPFlowIO` and `XPCFilterDataProvider` in no file. `DNSProxySystemResolvers.endpoints(from:)` and `endpoints(fromServers:)` are tested ([`DNSProxySettingsTests.swift:65-82`](../../../filter-platform/Tests/FilterPlatformTests/DNSProxySettingsTests.swift#L65)), `current` and `globalServers` are not.
- **Why it matters:** the untested code is the code that decides what happens to a paused flow: the 30 and 8 second timers, the 256 cap, late replies, stop, and the failure handler (BUG-PLAT-02 and BUG-PLAT-05 live there). The bridge's own fail-open tests ([`XPCDecisionBridgeTests.swift:143-153,226-257`](../../../filter-platform/Tests/FilterPlatformTests/XPCDecisionBridgeTests.swift#L143)) cover the bridge half only.
- **Fix direction:** characterization tests on the extracted `FlowDecisionTable` (SRP-PLAT-01) with a fake scheduler: timer allow, cap allow, late reply ignored, duplicate reply ignored, stop does not resume, failure handler resumes everything.

#### TST-PLAT-02 19 sleep sites and 6 wall-clock assertions in the platform tests
- **Severity:** Medium
- **Rules:** FR-49
- **Where:** platform: [`DNSBlockingTests.swift:20,191`](../../../filter-platform/Tests/FilterPlatformTests/DNSBlockingTests.swift#L20), [`DNSProxyFlowTests.swift:81,183,206,210`](../../../filter-platform/Tests/FilterPlatformTests/DNSProxyFlowTests.swift#L81), [`DNSExceptionTests.swift:200`](../../../filter-platform/Tests/FilterPlatformTests/DNSExceptionTests.swift#L200), [`DNSProxyCoreTests.swift:72,193,196`](../../../filter-platform/Tests/FilterPlatformTests/DNSProxyCoreTests.swift#L72), [`XPCDecisionBridgeTests.swift:44,51,186,222`](../../../filter-platform/Tests/FilterPlatformTests/XPCDecisionBridgeTests.swift#L44), [`DNSTelemetryTests.swift:29,98,101,344,348`](../../../filter-platform/Tests/FilterPlatformTests/DNSTelemetryTests.swift#L29). ES: [`EndpointSecurityPlatformTests.swift:162,196`](../../../endpoint-security/Tests/EndpointSecurityPlatformTests/EndpointSecurityPlatformTests.swift#L162).
- **Evidence:** the 19 platform sites are of three kinds. Six simulate latency or a hang inside a fake and are legitimate (`ScriptedUpstream` sleeping 20 ms, 5 s, 30 s or 60 s so a task can be cancelled, `FakeBlockChecker.delay`, the hanging sink). Six are poll loops waiting for real asynchronous work (`eventually` at `DNSProxyFlowTests.swift:81`, four `for _ in 0..<100 ... sleep(10 ms)` loops in the bridge tests, one in the exception tests) and could await a completion instead. Seven are fixed waits that order two real events (50 ms, 100 ms, 200 ms, 300 ms, 500 ms), the weakest kind. The wall-clock assertions are `XCTAssertLessThan(Date().timeIntervalSince(started), N)` at six platform sites with N between 0.35 and 3, and one more in the ES tests ([`EndpointSecurityPlatformTests.swift:220`](../../../endpoint-security/Tests/EndpointSecurityPlatformTests/EndpointSecurityPlatformTests.swift#L220)).
- **Why it matters:** the fixed waits and the wall-clock bounds are the flaky tests of a loaded machine. `testPeriodicReportingStartsAndStops` needs between 3 and 11 reports in 300 ms.
- **Fix direction:** inject the scheduler and clock (CC-PLAT-05), await the fake's own completion for the poll loops, keep the simulated-latency sleeps behind a `TestClock`, and replace elapsed-time asserts by asserting that the handler returned before a controllable deadline fired.

#### TST-PLAT-03 XCTest everywhere, `@testable` in every file, several classes per file
- **Severity:** Low
- **Rules:** FR-49, FR-11, FR-28
- **Where:** all 11 test files (16 classes). [`DNSExceptionTests.swift:17,76,182,205`](../../../filter-platform/Tests/FilterPlatformTests/DNSExceptionTests.swift#L17) holds four classes. [`DNSTelemetryTests.swift:22,177,289,354`](../../../filter-platform/Tests/FilterPlatformTests/DNSTelemetryTests.swift#L22) holds four.
- **Evidence:** every file imports `XCTest` and all 11 use `@testable import`. 95 test lines are over 160 characters (32 in `DNSTelemetryTests.swift`). `DNSProxySettingsTests` tests `DNSProxySystemResolvers`, which is a different type in a different file.
- **Why it matters:** the files do not map to production types, so a reader cannot find the test of `DNSRoutingTable` without opening `DNSExceptionTests.swift`.
- **Fix direction:** one suite per production type in a file of that name, `package` access instead of `@testable` once the pure target exists (DIP-PLAT-01), and behaviour-sentence names.

#### TST-PLAT-04 No contract suite for protocols with several conformers
- **Severity:** Medium
- **Rules:** FR-19
- **Where:** `DNSUpstream` (`ResolverUpstream`, `DNSRoutedUpstream`, `ScriptedUpstream`), `DNSDatagramIO` and `DNSStreamIO` (NE adapters and fakes in [`DNSProxyFlowTests.swift:7,38`](../../../filter-platform/Tests/FilterPlatformTests/DNSProxyFlowTests.swift#L7)), `ProcessLifecycleSource` (real and fake), `DNSActiveProfileSource` (sink and test scripts)
- **Evidence:** each fake is defined once, which is good, but no test runs the same cases against a fake and a production conformer. The fakes keep the documented contract ("`close` idempotent, makes pending `read` complete") only by the author's care.
- **Why it matters:** the NE adapters are the only production `DNSFlowIO` and are untested, so the fakes could drift from them unnoticed.
- **Fix direction:** a shared `DNSFlowIOContract` suite run against the fakes, and against the NE adapters with a loopback NE flow where the SDK allows.

#### TST-PLAT-05 The real Endpoint Security source has never run **(ES)**
- **Severity:** Low
- **Rules:** FR-49
- **Where:** [`EndpointSecurityClient.swift:6-9`](../../../endpoint-security/EndpointSecurityClient.swift#L6), [`EndpointSecurityPlatformTests.swift:11-26`](../../../endpoint-security/Tests/EndpointSecurityPlatformTests/EndpointSecurityPlatformTests.swift#L11)
- **Evidence:** the header says "Source only in this repository: it has never been run, because no such entitlement exists here". The tests build `es_message_t` values in zeroed memory and feed them to `ESEventConversion` and the relay, which is the right approach for the conversion. `token(_:)` ends in `throw XCTSkip("could not derive distinct tokens")`, which would hide a regression as a skip.
- **Why it matters:** `es_new_client`, subscription and mute are untested, and the whole ES area has 11 tests.
- **Fix direction:** keep the zeroed-memory tests, add an `ESClientAPI` port over the four C calls with a fake so start and stop order and error mapping are testable, and replace the `XCTSkip` by a failure.

### 4.8 Defects

#### BUG-PLAT-01 A cancelled timer in `DNSBlockGate.verdict` can report `.unavailable` in place of the real answer
- **Verdict:** Confirmed (timing window, low probability)
- **Severity:** Medium
- **Rules:** FR-38, FR-39
- **Where:** [`DNSProxyCore.swift:388-396`](../../../filter-platform/DNSProxyCore.swift#L388)
- **Evidence:**
```swift
let result: DNSBlockCheckResult = await withCheckedContinuation { continuation in
    let once = Once(continuation)
    let timer = Task { try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)); once.finish(.unavailable) }
    Task { let value = await task.value; timer.cancel(); once.finish(value) }
}
```
- **Trace:** when the service answers first, the second task calls `timer.cancel()` and then `once.finish(value)`. The cancel makes the sleeping timer throw, `try?` swallows the throw, and the timer task continues to `once.finish(.unavailable)`. The two `finish` calls run on different threads and the first wins. If the timer task is scheduled between `cancel()` and `finish(value)`, the real `.blocked` result is discarded, the name resolves normally, and the code at line 394 suspends blocking for `retryAfterFailure` (1 second) as if the service were down.
- **Why it matters:** a blocked tracker domain resolves, and for one second no query is checked. It is rare on an idle machine and more likely under load. No test covers it ([`DNSBlockingTests.swift`](../../../filter-platform/Tests/FilterPlatformTests/DNSBlockingTests.swift) uses a fixed delay).
- **Fix direction:** check `Task.isCancelled` after the sleep before finishing (the pattern FR-38 allows), or use the shared `withDeadline` primitive. Add a regression test with an injected scheduler.

#### BUG-PLAT-02 A bridge failure before the failure handler is registered leaves a dead bridge and no reconnect
- **Verdict:** Confirmed (narrow window)
- **Severity:** Medium
- **Rules:** FR-05, FR-39
- **Where:** [`FilterDataProvider.swift:127-143`](../../../filter-platform/FilterDataProvider.swift#L127), [`XPCDecisionBridge.swift:159`](../../../filter-platform/XPCDecisionBridge.swift#L159) and [`:223`](../../../filter-platform/XPCDecisionBridge.swift#L223)
- **Evidence:**
```swift
self.state.async {
    guard !self.stopping, self.bridge == nil, error == nil else { candidate.stop(); if error != nil { self.scheduleReconnect() }; return }
    self.bridge = candidate; self.reconnectDelay = 2
    candidate.setFailureHandler { [weak provider = self, weak failed = candidate] _ in
```
- **Trace:** the start callback runs on the bridge queue after `phase = .running`. The provider hops to `state`, publishes `bridge`, then calls `setFailureHandler`, which hops back to the bridge queue. If the connection invalidates between the callback and that second hop, `fail` runs with `startup == nil` and `failureHandler == nil`, sets `phase = .stopped` and calls nobody. The handler is stored afterwards and `fail` never runs again (`guard phase != .stopped`). The provider now holds a non-nil, stopped bridge: `handleNewFlow` sees `bridge != nil`, calls `decide`, and the bridge answers allow at once ([`:102`](../../../filter-platform/XPCDecisionBridge.swift#L102)) for every flow until the extension restarts.
- **Why it matters:** the filter silently stays in pass-through with no reconnect attempt. The window is two queue hops, longer when the `state` queue is busy with a flood of new flows.
- **Fix direction:** pass the failure handler to `start` (or set it before `resume`), and have `setFailureHandler` call the handler at once when the bridge is already stopped.

#### BUG-PLAT-03 A flow whose remote text does not match its socket family is allowed without policy
- **Verdict:** Plausible
- **Severity:** High if it occurs
- **Rules:** FR-03
- **Where:** [`XPCDecisionBridge.swift:244-248`](../../../filter-platform/XPCDecisionBridge.swift#L244), [`FilterDataProvider.swift:53-62`](../../../filter-platform/FilterDataProvider.swift#L53)
- **Evidence:** the envelope requires `numericAddressFamily(remote.host) == flow.socketFamily`, and the remote text is `String(describing: host)`. The test pins the rejection: `XCTAssertNil(XPCDecisionBridge.envelope(flow(token, host: "192.0.2.7", family: AF_INET6)))` ([`XPCDecisionBridgeTests.swift:117`](../../../filter-platform/Tests/FilterPlatformTests/XPCDecisionBridgeTests.swift#L117)).
- **Trace:** `envelope` returns nil, `decide` completes with `serviceUnavailableVerdict`, which is allow ([`XPCDecisionBridge.swift:104`](../../../filter-platform/XPCDecisionBridge.swift#L104)). Two inputs hit this if macOS reports them in the shapes the code does not expect: an IPv4 destination on an `AF_INET6` dual-stack socket (reported as dotted IPv4 text with socket family 30), and a scoped IPv6 link-local address (text with `%en0`, which `inet_pton` rejects). I could not settle from code what `NEFilterSocketFlow` reports for either.
- **Why it matters:** many programs (browsers, Go and Java runtimes) use dual-stack sockets for IPv4 destinations. If they arrive as mismatched, a whole class of connections bypasses the policy and the history. The README promises the opposite ("Missing/unsupported facts deny").
- **Fix direction:** observe real flows for both shapes, normalize in `CapturedFlow(_:)` (strip the scope, treat an IPv4 address on an IPv6 socket as IPv4-mapped), and count and log a nil envelope instead of allowing it silently.

#### BUG-PLAT-04 A stop during the settings retry loop leaves a running proxy behind
- **Verdict:** Plausible
- **Severity:** Low
- **Rules:** FR-39
- **Where:** [`DNSProxyProvider.swift:173-184`](../../../filter-platform/DNSProxyProvider.swift#L173), [`:222-230`](../../../filter-platform/DNSProxyProvider.swift#L222)
- **Trace:** `startProxy` without options starts an unowned `Task` that loops up to 15 times with one-second sleeps. `stopProxy` takes the lock, finds `engine == nil` and returns, and the task is not cancelled. When the loop ends it calls `start(options:)`, which creates the engine, reporter, watcher and a new XPC channel, and calls the start completion handler after the stop completion was delivered.
- **Why it matters:** a leaked reporter and watcher after stop, and a completion handler called after stop. The extension process probably exits soon after `stopProxy` completes, which limits the damage.
- **Fix direction:** keep the start task, cancel it in `stopProxy`, and check a `stopped` flag under the lock before building the graph.

#### BUG-PLAT-05 A flow can be resumed before `handleNewFlow` returns `.pause()`
- **Verdict:** Plausible
- **Severity:** Medium
- **Rules:** FR-05
- **Where:** [`FilterDataProvider.swift:175-195`](../../../filter-platform/FilterDataProvider.swift#L175), [`XPCDecisionBridge.swift:102-104`](../../../filter-platform/XPCDecisionBridge.swift#L102)
- **Trace:** `handleNewFlow` registers the flow in `pending`, schedules `state.async { bridge.decide }`, and returns `.pause()` last. When `decide` completes immediately (bridge not running, table full, bad envelope), it calls the completion on the bridge queue, which does `state.async { finish }`, which calls `resumeFlow`. That can run on the `state` queue before the NE callback thread has returned `.pause()`. `finish` has already removed the entry and cancelled the timer, so if the SDK ignores an early resume, the later `.pause()` leaves the flow paused with nothing to resume it.
- **Why it matters:** a connection that hangs instead of being allowed. It is reachable in every fail-open situation that completes synchronously, including the state of BUG-PLAT-02.
- **Fix direction:** make the decision table return the verdict synchronously for the immediate cases (so `handleNewFlow` returns `.allow()` itself), and resume only flows it has already returned `.pause()` for.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Small ports owned by the consumer for every I/O edge | Each can be faked, and the DNS and bridge test classes rely on it | [`DNSProxyFlows.swift:6-21`](../../../filter-platform/DNSProxyFlows.swift#L6), [`DNSProxyCore.swift:18,46,327`](../../../filter-platform/DNSProxyCore.swift#L18), [`DNSProxyTelemetry.swift:277`](../../../filter-platform/DNSProxyTelemetry.swift#L277), [`ProcessLifecycleRelay.swift:5`](../../../endpoint-security/ProcessLifecycleRelay.swift#L5) |
| Pure routing policy with stated precedence | One owner for "which resolver", no I/O, tested table-driven | [`DNSProxyRoutingModel.swift:91-119`](../../../filter-platform/DNSProxyRoutingModel.swift#L91), [`DNSExceptionTests.swift:20-70`](../../../filter-platform/Tests/FilterPlatformTests/DNSExceptionTests.swift#L20) |
| The service decides blocking, the proxy only answers | FR-03 and FR-04 hold for DNS blocking, and the gate caches, bounds and fails open in one class | [`DNSProxyCore.swift:207-219`](../../../filter-platform/DNSProxyCore.swift#L207), [`:332-415`](../../../filter-platform/DNSProxyCore.swift#L332) |
| An exception never falls back to the encrypted resolver, and no system resolver means SERVFAIL | A private name is not leaked to a public resolver | [`DNSProxyRoutingModel.swift:94`](../../../filter-platform/DNSProxyRoutingModel.swift#L94), [`DNSProxyRouting.swift:85-86`](../../../filter-platform/DNSProxyRouting.swift#L85), [`DNSExceptionTests.swift:133`](../../../filter-platform/Tests/FilterPlatformTests/DNSExceptionTests.swift#L133) |
| Strict, versioned settings decoder | Unknown keys, wrong types and out-of-range values all throw, and a missing configuration refuses to start instead of choosing a resolver | [`DNSProxySettings.swift:133-136`](../../../filter-platform/DNSProxySettings.swift#L133), [`DNSProxySettingsTests.swift:30-63`](../../../filter-platform/Tests/FilterPlatformTests/DNSProxySettingsTests.swift#L30) |
| `XPCDecisionBridge` phase enum, single-completion discipline and report ordering | Late and duplicate replies are harmless, and the live outage has regression tests | [`XPCDecisionBridge.swift:14`](../../../filter-platform/XPCDecisionBridge.swift#L14), [`:160-166`](../../../filter-platform/XPCDecisionBridge.swift#L160), [`XPCDecisionBridgeTests.swift:226-257`](../../../filter-platform/Tests/FilterPlatformTests/XPCDecisionBridgeTests.swift#L226) |
| The deny-only-after-the-service-answered rule | Only an open alert that nobody answers blocks, so a silent service cannot block the machine | [`XPCDecisionBridge.swift:147-158`](../../../filter-platform/XPCDecisionBridge.swift#L147) |
| Pinned peer before any data | `ready` round trip answered by a peer that meets the code requirement precedes every payload | [`DNSProxyProvider.swift:307-314`](../../../filter-platform/DNSProxyProvider.swift#L307), [`XPCDecisionBridgeTests.swift:126-141`](../../../filter-platform/Tests/FilterPlatformTests/XPCDecisionBridgeTests.swift#L126) |
| Every queue, buffer and table is bounded and counts what it drops | No unbounded growth in a system extension | [`DNSProxyFlows.swift:23-27,141`](../../../filter-platform/DNSProxyFlows.swift#L23), [`ProcessLifecycleRelay.swift:35-45`](../../../endpoint-security/ProcessLifecycleRelay.swift#L35), [`DNSProxyTelemetry.swift:113-115`](../../../filter-platform/DNSProxyTelemetry.swift#L113) |
| Log text cannot be forged | Bytes outside letters, digits, hyphen and underscore become `\DDD` | [`DNSProxyTelemetry.swift:67-75`](../../../filter-platform/DNSProxyTelemetry.swift#L67) |
| Endpoint Security extension is observation-only and isolates the C API | Two event types, no authorization, conversion copies and keeps no pointer, source behind a port | [`EndpointSecurityClient.swift:6-10`](../../../endpoint-security/EndpointSecurityClient.swift#L6), [`ESEventConversion.swift:5-21`](../../../endpoint-security/ESEventConversion.swift#L5) |
| Flow engine owns every task and cancels it | `stop()` cancels and awaits every session | [`DNSProxyFlows.swift:69-107`](../../../filter-platform/DNSProxyFlows.swift#L69), [`DNSProxyFlowTests.swift:193-213`](../../../filter-platform/Tests/FilterPlatformTests/DNSProxyFlowTests.swift#L193) |
| Injected clock in `DNSBlockGate` and `DNSTelemetryCollector` | The reason their timing is tested without sleeping | [`DNSProxyCore.swift:347,354-356`](../../../filter-platform/DNSProxyCore.swift#L347), [`DNSProxyTelemetry.swift:127,137`](../../../filter-platform/DNSProxyTelemetry.swift#L127) |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | Partial | `XPCDNSProxyProvider.start` is the composition and also holds state ([`DNSProxyProvider.swift:188-220`](../../../filter-platform/DNSProxyProvider.swift#L188)). |
| FR-02 | Partial | `FilterDataProvider` and `XPCDNSObservationSink` each own several jobs (SRP-PLAT-01, 02). All types have under 15 stored properties. |
| FR-03 | Partial | Routing and blocking decisions are pure or in the service. The flow decision and its timers are tied to `resumeFlow` (SRP-PLAT-01). |
| FR-04 | Open | The fail mode in 9 sites (DIP-PLAT-03), the pinned client three times (DIP-PLAT-02), the 30/8 limit twice (CC-PLAT-07). |
| FR-05 | Partial | `XPCDecisionBridge.Phase` is an enum. The provider's connection state is three flags and the bridge's `Active` has `inFlight`, `closing` and `queued`. |
| FR-06 | Partial | System resolvers are refreshed only when a new flow arrives (CC-PLAT-11). |
| FR-07 | Supported | Outcomes are return values. The handler's `inout trace` is a per-call out parameter. |
| FR-08 | N/A | No views. |
| FR-09 | Partial | A dynamic store read on every new flow (CC-PLAT-11). Getters are pure. |
| FR-10 | Partial | English failure text built in the extension and shown by the app (CC-PLAT-09). |
| FR-11 | Partial | `DNSProxyCore.swift` five concepts, `DNSProxyProvider.swift` four, test files with 4 classes (SRP-PLAT-03, 05, TST-PLAT-03). |
| FR-12 | N/A | No screens. |
| FR-13 | Partial | Two `default:` over app enums (OCP-PLAT-01). The other 13 are over external values. |
| FR-14 | N/A | No declared lists. |
| FR-15 | N/A | No Swift and JavaScript vocabulary. |
| FR-16 | N/A | No data sources. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | N/A | No reusable components. |
| FR-19 | Open | No contract suites for 5 multi-conformer protocols (TST-PLAT-04). A fake ships in production (DIP-PLAT-04). |
| FR-20 | Supported | Settings fail strictly and never become an empty configuration. `globalServers()` empty throws `noUsableSystemResolver`. |
| FR-21 | Supported | No protocol extension with a requirement body. |
| FR-22 | N/A | No identity types. |
| FR-23 | Partial | Settings schema is versioned and strict, but keys are written 3 times and there is no golden fixture (OCP-PLAT-02). XPC JSON payloads have no golden tests. |
| FR-24 | Open | 24 sites outside any allow-list plus one `nonisolated(unsafe)`, all guarded, Swift 5 mode (CC-PLAT-01). |
| FR-25 | N/A | No views or app root. |
| FR-26 | Partial | `ProviderRPC` has 11 requirements (ISP-PLAT-01). `DecisionBridge` has 6. |
| FR-27 | N/A | No observable services. |
| FR-28 | Partial | 27 `[String: Any]`, justified at the plist edge only (CC-PLAT-08). `@testable` in 11 test files. |
| FR-29 | Supported | Pure code takes values. `DNSProxySystemResolvers` converts NE records at the edge. |
| FR-30 | Partial | `NetworkDNSTransport()` as a default argument, `Bundle.main` defaults (DIP-PLAT-05). |
| FR-31 | Partial | One mutable static hook, unused (DIP-PLAT-05). |
| FR-32 | Partial | NetworkExtension, SystemConfiguration and NSXPC are confined to this layer and ports are consumer-owned, but pure logic is in the same module (DIP-PLAT-01). |
| FR-33 | Partial | 10 `Date()`, uptime not injected in flows and handler. Two classes take a clock (CC-PLAT-05). |
| FR-34 | Partial | Dependencies point down, but the app compiles platform files by path (DIP-PLAT-01). |
| FR-35 | Partial | Policy is in the service. DNS wire, routing and aggregation sit in the platform folder rather than behind a Core port (DIP-PLAT-01). |
| FR-36 | Open | `FakeProcessLifecycleSource` compiled into the extension (DIP-PLAT-04). |
| FR-37 | Partial | `XPCBridgeError` is typed. Settings and gate errors are strings, decision failures are discarded (CC-PLAT-04, 09). |
| FR-38 | Open | 33 `try?`, three on the decision path without a log (CC-PLAT-04). |
| FR-39 | Partial | Watcher, reporter, relay and engine own their tasks. The start task and two deadline races do not (CC-PLAT-06). |
| FR-40 | Partial | Mach service names and plist keys are literals in three places. Settings keys three times (DIP-PLAT-02, OCP-PLAT-02). |
| FR-41 | Open | 3 functions over 40, 82 lines over 160, nesting 6, a 12-parameter init (CC-PLAT-02, 03). |
| FR-42 | Partial | Two private structs named `Pending` in different files, four one-shot gate classes with four names, `DNSResolverRole.none` next to `Optional.none`. |
| FR-43 | Open | Literal durations and caps in logic (CC-PLAT-07). |
| FR-44 | N/A | No views. |
| FR-45 | Partial | Header comments narrate vendor research and a live test, and the README and one comment state the opposite of the code (CC-PLAT-10). |
| FR-46 | Partial | English strings in the extension (CC-PLAT-09). |
| FR-47 | Partial | Unused hook, unused method, test-only members and logs in the source tree (CC-PLAT-10). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Open | XCTest, 21 sleep sites, 7 wall-clock asserts, `@testable`, and no test of the filter provider (TST-PLAT-01 to 05). |

## 7. Proposed fix order for this area

1. Fix BUG-PLAT-01 with a regression test (check cancellation after the sleep, or use one `withDeadline` primitive). Closes BUG-PLAT-01 and part of CC-PLAT-06.
2. Write characterization tests for the current fail-open matrix in `XPCDecisionBridge` (every situation in DIP-PLAT-03 as a table row: result and whether a report is sent). Then introduce `AvailabilityPolicy` with the same values and replace the nine literal sites. Closes DIP-PLAT-03 without changing behaviour. Decide the overload question as a separate change.
3. Extract `FlowDecisionTable` and the `FlowResumer` port from `FilterDataProvider` with an injected scheduler, pin today's behaviour with tests, then fix BUG-PLAT-02 (register the failure handler before the bridge is published) and BUG-PLAT-05 (return the immediate verdict from `handleNewFlow`) as separate commits with regression tests. Closes SRP-PLAT-01, TST-PLAT-01, BUG-PLAT-02, BUG-PLAT-05, and the 30/8 half of CC-PLAT-07.
4. Settle BUG-PLAT-03 on a real machine (log what NE reports for a dual-stack connection and a link-local one), then normalize in `CapturedFlow(_:)` with a test, and log a nil envelope. Closes BUG-PLAT-03 and part of CC-PLAT-04.
5. Extract `PinnedXPCChannel` and the shared `OneShot` and `Locked` primitives, move the three clients onto them, split `XPCDNSObservationSink` into role clients, and put `@unchecked Sendable` in the one primitives file. Closes DIP-PLAT-02, SRP-PLAT-02, CC-PLAT-01.
6. Split `ProviderRPC` into per-role protocols (service owner, coordinate with the SVC audit). Closes ISP-PLAT-01.
7. Create the pure `DNSProxyCore` target, move the settings, routing model, routing, handler, flows, frame buffer, block gate and telemetry into it (one file per concept), and make the app and the extension depend on it instead of compiling files by path. Closes DIP-PLAT-01, SRP-PLAT-03, SRP-PLAT-05, SRP-PLAT-06, DIP-PLAT-05 (transport default).
8. Extract `DNSProxyComposition`, own and cancel the start task, delete `activeProfileSourceFactory` and `applyActiveProfile`. Closes SRP-PLAT-04, BUG-PLAT-04, CC-PLAT-10 (dead code).
9. Replace the setting dictionary hand-parsing with a `Codable` document and a golden fixture. Closes OCP-PLAT-02, CC-PLAT-08, CC-PLAT-09 (settings errors), and FR-23.
10. Split `process`, `report` and `init(dictionary:)` at their stage boundaries (appendix), wrap lines at 160, name the literals. Closes CC-PLAT-02, CC-PLAT-03, CC-PLAT-07, OCP-PLAT-01.
11. Replace sleeping tests by the injected scheduler and clock, move `FakeProcessLifecycleSource` to the test target, add contract suites, one suite per production type. Closes TST-PLAT-02 to 05, DIP-PLAT-04, CC-PLAT-05.
12. Replace `try?` on the decision path with logged `do/catch`, add logs to the ES client, correct the README fail-mode text. Closes CC-PLAT-04, CC-PLAT-12, CC-PLAT-10 (docs).

## Appendix: size review

The size report lists three items in these modules. No file is over 400 code lines and no type is over 300. The other rows are items I looked at because they hold several concepts or sit just under a threshold.

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `filter-platform/DNSProxySettings.swift` | `DNSProxySettings.init(dictionary:)` (line 133) | 79 | split planned | Four independent sections (source and resolvers, numeric limits, exceptions, profiles) go to `decodeSource`, `decodeLimits`, `decodeExceptions`, `decodeProfiles`, or the whole function disappears when the settings become a `Codable` document (OCP-PLAT-02). |
| `filter-platform/DNSProxyCore.swift` | `DNSQueryHandler.process` (line 190) | 65 | split planned | Stage boundaries already exist as comment-separated blocks: `validate`, `blockedReply`, `forward`, `deliver` (truncate and observe). The `trace` inout becomes a value returned by each stage. |
| `filter-platform/DNSProxyTelemetry.swift` | `DNSTelemetryCollector.report` (line 210) | 61 | split planned | Summary aggregation and the per-resolver card are separate concerns and the nested `card` function is a method on a pure `DNSMetricsAggregator` (SRP-PLAT-06). |
| `filter-platform/DNSProxyProvider.swift` | file | 398 | split planned | Four concepts by responsibility: system resolvers, NE flow adapters, provider, service channel (SRP-PLAT-05). |
| `filter-platform/DNSProxyCore.swift` | file | 338 | split planned | Five concepts by responsibility (SRP-PLAT-03). |
| `filter-platform/XPCDecisionBridge.swift` | `XPCDecisionBridge` | 262 | one concept | One role (filter decisions) with one queue and one phase enum. Its three small machines share that queue. Only the generic channel part leaves (DIP-PLAT-02). |
| `filter-platform/XPCDecisionBridge.swift` | file | 256 | one concept | The bridge, its error enum and the entry subclass that supplies its configuration. |
| `filter-platform/DNSProxyTelemetry.swift` | file | 274 | split planned | Event model, log text, collector, reporter. Four concepts, each small, and the collector split in SRP-PLAT-06. |
| `filter-platform/DNSProxyFlows.swift` | `DNSProxyEngine` | 128 | one concept | Owns the lifetime of every proxied flow. The two flow loops share limits, idle watch and shutdown. |
| `filter-platform/FilterDataProvider.swift` | `FilterDataProvider` | 139 | split planned | Adapter, decision table and connection state (SRP-PLAT-01). |
| `filter-platform/DNSProxyProvider.swift` | `XPCDNSObservationSink` with extensions | 225 | split planned | One channel and four role clients (SRP-PLAT-02). |
| `endpoint-security/*.swift` (6 files) | all types | 27 to 82 each | one concept | Each file holds one type or one port and its error enum. |
