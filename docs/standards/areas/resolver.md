# DNS resolver transports

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 32 findings below, 10 are closed,
> 22 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#res). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `dns-resolver/` (`Package.swift`, `Sources/DNSResolver`, `Tests/DNSResolverTests` with `Fixtures/`); 15 Swift files,
3,516 lines (1,801 source, 1,712 tests, 3 manifest). In code lines without comments and blanks: 1,561 source, 1,538 tests.
Fixtures (PKI material, Node interop server), `Verification/*.log`, `checkpoint.json` and `WORKLOG.md` are not Swift and are
not counted.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | The wire sessions and the pool are well separated, but `HTTPWire.swift` holds two protocols, `handle` decodes every frame type inline and one "exactly-once exchange" is written three times. |
| O Open/closed | Weak | A new transport touches 20 protocol checks in 3 files, because `ResolverEndpoint` and `NetworkExchange` switch on `ResolverProtocol` everywhere. |
| L Liskov substitution | Mixed | `HTTPSDNSTransport` conforms to `DNSExchangeTransport` but rejects every endpoint except DoH, and no contract suite runs across the transports. |
| I Interface segregation | Mixed | Ports are small (`DNSExchangeTransport`, `DoHLink`), but `ResolverEndpoint` is one struct for five protocols and test-only members ship in production. |
| D Dependency inversion | Weak | Two process-wide static pools, default arguments that build live transports, a test-anchor branch inside the production trust check and no clock. |
| Clean code | Mixed | Strong protocol discipline and bounded inputs, but 52 production lines over 160 characters, one stringly `transport(String)` error for dozens of causes and two typed trust errors that are never thrown. |
| Tests | Mixed | 86 tests with a real sans-I/O wire suite and a scripted network, but 13 timing sites, no transport contract suite, duplicated doubles and no DoT/DoQ pin test. |

## 1. Summary

- **The DNS transports are one protocol in name only.** `DNSExchangeTransport` ([`Model.swift:59`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L59))
  has two production conformers. `NetworkDNSTransport` serves UDP, TCP, DoT and DoQ and delegates DoH to
  `HTTPSDNSTransport`, which rejects everything else ([`HTTPSTransport.swift:46`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L46)).
  No suite runs one set of behaviours (query-ID restoration, timeout, cancellation, invalid endpoint) against every
  transport (LSP-RES-01, TST-RES-02).
- **`HTTPWire.swift` is not a pool and not one concept.** The connection pool is already its own file
  ([`DoHConnectionPool.swift`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift)). `HTTPWire.swift` (451 code lines)
  mixes the HTTP/2 frame codec, the HTTP/2 connection state machine, an unrelated HTTP/1.1 session and the shared request
  target and response policy. Split by protocol, not by size (SRP-RES-01).
- **`HTTP2DoHConnection.handle` is 94 code lines of per-frame decoding in one switch** with six hand-written big-endian
  reads ([`HTTPWire.swift:217-314`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L217)). `HTTP1DoHSession.step` (49
  lines) is a plain state-machine switch and stays whole (SRP-RES-02).
- **Authentication failures are never reported as authentication failures.** `ResolverError.trustFailure`, `.pinMismatch`
  and `.invalidCertificate` are never thrown. A wrong pin or a certificate for another name surfaces as
  `.transport(String)`, and the DNS proxy's "resolver authentication failed" mapping is unreachable for them
  ([`DNSProxyTelemetry.swift:101`](../../../filter-platform/DNSProxyTelemetry.swift#L101)). The tests pin the wrong
  behaviour (BUG-RES-01).
- **Hidden global state.** `HTTPSDNSTransport` builds one process-wide pool and one session cache as `private static let`
  ([`HTTPSTransport.swift:15-16`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L15)) and every
  `NetworkDNSTransport()` or `HTTPSDNSTransport()` shares them. There is no production shutdown path (DIP-RES-02).
- **Test code is inside the production trust check.** `TLSVerificationContext.evaluate` swaps the trust anchors and the
  verify date when `testAnchorsDER` is set ([`TLSAuthentication.swift:63-70`](../../../dns-resolver/Sources/DNSResolver/TLSAuthentication.swift#L63)).
  Only internal initialisers reach it, but a branch that replaces anchors does not belong in the code that decides trust
  (DIP-RES-03).
- **`@unchecked Sendable` appears 9 times in 4 files** (10 matches including one comment). All are confined to one serial
  `DispatchQueue` and the reason is documented once ([`DoHConnectionPool.swift:11`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L11)).
  The confinement is sound, but FR-24 wants the pattern in one primitives file (CC-RES-08).
- **The "one query, one deadline, exactly one completion" machine exists three times:** `NetworkExchange`, `DoHURLExchange`
  and `DoHPooledRequest` each hold a continuation, an optional outcome, a timer and a `finish` that guards re-entry
  (SRP-RES-03).
- **Time is not injectable.** Four `DispatchTime.now()` reads, two `Task.sleep` timers and six `asyncAfter` timers use real
  time, so 13 test sites wait on real clocks and four assertions compare wall-clock elapsed time (DIP-RES-04, TST-RES-01).
- **Size and width.** 52 production lines and 162 lines in all exceed 160 characters (worst: 318 characters at
  [`Model.swift:26`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L26)). The package has no `[String: Any]`, no `Date()`,
  no `FileManager` and no force-unwrap outside six guarded sites (CC-RES-01, CC-RES-05).
- **Strong points to keep:** sans-I/O wire sessions that tests drive without sockets, the `DoHLink` port with a scripted
  network, strict DNS validation, an always-on verify block with a constant-time pin compare, and structured-concurrency
  failover (section 5).

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `Model.swift` | 89 | `ResolverError`, `ResolverProtocol`, `ResolverEndpoint`, `DNSWireExchange`, `DNSExchangeEvidence`, `DNSExchangeTransport`, `DNSValidation`, `DNSFrameDecoder` | Endpoint value and validation, error taxonomy, the transport port, DNS query and response validation, stream framing | `PolicyCore.DNSWireParser`, `Network` (address parsing) | Grab bag named `Model` (SRP-RES-04) |
| `FailoverResolver.swift` | 63 | `Resolution`, `FailoverResolver` | Race primary against a delayed secondary, global deadline | `DNSExchangeTransport`, `DNSValidation` | One concept, no clock (DIP-RES-04) |
| `NetworkTransport.swift` | 145 | `NetworkDNSTransport`, `NetworkExchange` | Route by kind, UDP to TCP fallback, DoQ ID zeroing, per-protocol connection set-up, framing, UDP retransmit, deadline | `Network`, `Security`, `TLSVerificationContext`, `HTTPSDNSTransport` | One router plus one overloaded class (OCP-RES-01, SRP-RES-03) |
| `HTTPSTransport.swift` | 184 | `HTTPSDNSTransport`, `DoHSessionCache`, `DoHCachedSession`, `DoHURLExchange` | Choose pool or URLSession path, the whole URLSession path (cache, delegate, exchange), static shared state | `URLSession`, `DoHConnectionPool` | Two concepts in one file (SRP-RES-05, DIP-RES-02) |
| `HTTPSBootstrap.swift` | 67 | `NWDoHLink`, `NWDoHLinkFactory` | One TLS link to a numeric address with SNI, verify block and ALPN | `Network`, `TLSVerificationContext`, `DoHLink` | One concept, file name does not say so (SRP-RES-05) |
| `DoHConnectionPool.swift` | 262 | `DoHLinkEvent`, `DoHLink`, `DoHLinkFactory`, `DoHConnectionPool`, `DoHEndpointState`, `DoHPooledRequest`, `DoHPooledConnection` | Per-endpoint connection reuse, HTTP/1.1 growth, retry once, idle close | `HTTP2DoHConnection`, `HTTP1DoHSession`, `DoHLink` | One concept (pooling), three classes (sections 3.3, 3.4) |
| `HTTPWire.swift` | 451 | `DoHRequestTarget`, `DoHSessionProgress`, `DoHWireSession`, `DoHResponseValidation`, `HTTP2Frame`, `HTTP2FrameBuffer`, `HTTP2DoHConnection`, `HTTP2DoHSession`, `HTTP1DoHSession` | Request target, response policy, HTTP/2 codec and state machine, HTTP/1.1 session | `HPACK` | Two protocols in one file (SRP-RES-01) |
| `HPACK.swift` | 228 | `HPACKHuffman`, `HPACKDecoder`, `HPACKEncoder`, `HPACKHeader`, `HPACKError` | RFC 7541 decode and a literal-only encode | none | One concept, tested against RFC vectors |
| `TLSAuthentication.swift` | 72 | `SPKIFingerprint`, `DERElement`, `TLSVerificationContext` | SPKI hash from a certificate, trust evaluation with optional pin and test anchors | `Security`, `CryptoKit` | Test branch in trust (DIP-RES-03) |
| `Tests/ResolverTests.swift` | 99 | `ScriptedTransport`, `ResolverTests` | Validation, framing, failover race | `DNSExchangeTransport` | Name covers three production types |
| `Tests/TransportTests.swift` | 188 | `FixtureURLProtocol`, `LoopbackFixture`, `TransportTests` | URLSession DoH fixtures, real loopback TCP, UDP, DoT and DoQ negatives | `Network` | Mixed subjects, own doubles (TST-RES-03) |
| `Tests/BootstrapDoHTests.swift` | 364 | `TestPKI`, `LocalDoHServer`, `BootstrapDoHTests`, `BootstrapDoHInteropTests` | Real TLS server on loopback, authentication, Node interop | `Security`, `Network`, `Process` | Large double plus tests (TST-RES-04) |
| `Tests/ConnectionReuseTests.swift` | 642 | `HTTP2ConnectionTests`, `HTTP1KeepAliveTests`, `ScriptedNetwork`, `ScriptedLink`, `ConnectionPoolTests`, `CountingURLProtocol`, `URLSessionReuseTests`, `LoopbackReuseTests` | Five subjects and four doubles | all of the above | Split by subject (TST-RES-04) |
| `Tests/HTTPWireTests.swift` | 245 | `HPACKTests`, `HTTPSessionTests` | HPACK vectors, HTTP/2 and HTTP/1.1 sessions without sockets | `HPACK`, `HTTPWire` | Good, wrong file for HPACK |

## 3. Responsibility maps of the major types

### 3.1 `NetworkExchange` ([`NetworkTransport.swift:36-151`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L36), 9 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Build `NWParameters` per protocol (UDP, TCP, DoT with SNI, TLS 1.2 floor and optional verify, DoQ with ALPN) | [`NetworkTransport.swift:46-72`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L46) | `connection`, `kind` | `NWProtocolTLS`, `NWProtocolQUIC`, `TLSVerificationContext` |
| Install the trust verify block | [`NetworkTransport.swift:73-78`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L73) | none | `TLSVerificationContext.evaluate` |
| Exactly-once completion, deadline timer, cancellation | [`NetworkTransport.swift:79-99`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L79), [`145-150`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L145) | `continuation`, `outcome`, `timer` | `DispatchQueue` |
| Send with per-protocol framing | [`NetworkTransport.swift:100-110`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L100) | none | `DNSFrameDecoder.encode` |
| UDP retransmit every second | [`NetworkTransport.swift:111-123`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L111) | none | `DispatchQueue.asyncAfter` |
| Receive and decode (datagram or stream) | [`NetworkTransport.swift:124-144`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L124) | `decoder` | `DNSFrameDecoder` |

**Verdict.** One class does four protocols' set-up, framing and retransmit plus the lifecycle. The lifecycle belongs to the
shared one-shot primitive (SRP-RES-03), the rest to one small strategy per protocol (OCP-RES-01).

### 3.2 `HTTP2DoHConnection` ([`HTTPWire.swift:96-356`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L96), 12 stored properties, 261 lines)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Connection preface and SETTINGS | [`HTTPWire.swift:142-145`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L142) | none | `HTTP2Frame` |
| Admit queries by server limit, send window and stream window, encode HEADERS and DATA | [`HTTPWire.swift:149-190`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L149) | `queued`, `streams`, `nextStream`, `sendWindow`, `peerStreamWindow`, `peerMaxConcurrent` | `HPACKEncoder` |
| Cancel one stream with RST_STREAM | [`HTTPWire.swift:158-167`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L158) | `streams`, `queued` | none |
| Frame dispatch and per-frame decoding (SETTINGS, PING, WINDOW_UPDATE, PRIORITY, GOAWAY, RST_STREAM, HEADERS, CONTINUATION, DATA) | [`HTTPWire.swift:217-314`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L217) | `sawServerSettings`, `openBlock`, `goneAway` | `HTTP2FrameBuffer` |
| Header block decode and response head validation | [`HTTPWire.swift:316-349`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L316) | `decoder`, `streams` | `HPACKDecoder` |
| Per-stream completion through the shared response policy | [`HTTPWire.swift:351-355`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L351) | `streams` | `DoHResponseValidation` |

**Verdict.** One concept: the sans-I/O state of one HTTP/2 client connection. It stays one type. Only `handle` needs its
per-frame work extracted (SRP-RES-02).

### 3.3 `DoHPooledConnection` ([`DoHConnectionPool.swift:160-325`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L160), 7 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Phase machine (connecting, http1, http2, closed) and ALPN choice | [`DoHConnectionPool.swift:161-210`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L161) | `phase` | `DoHLinkEvent` |
| Hand a request to HTTP/2 streams or the single HTTP/1.1 slot | [`DoHConnectionPool.swift:222-235`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L222) | `h2`, `h2Requests`, `h1` | `HTTP2DoHConnection`, `HTTP1DoHSession` |
| Release an aborted request | [`DoHConnectionPool.swift:238-249`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L238) | same | same |
| Feed received bytes and apply progress | [`DoHConnectionPool.swift:251-276`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L251) | `served` | same |
| Decide retry once on a stale connection, fail the connection | [`DoHConnectionPool.swift:281-304`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L281) | `served` | `DoHEndpointState` |
| Idle timer | [`DoHConnectionPool.swift:316-324`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L316) | `idleTimer` | `DoHConnectionPool.scheduleIdle` |

**Verdict.** One concept (one pooled connection). The retry rule (`failed`, lines 281-286) is a three-line decision kept
beside the I/O. It is covered by pool tests, so it needs no extraction.

### 3.4 `DoHConnectionPool` ([`DoHConnectionPool.swift:35-131`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L35), 4 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Entry point, deadline and cancellation | [`DoHConnectionPool.swift:47-54`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L47), [`68-95`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L68) | `endpoints`, `nextTag` | `DoHPooledRequest` |
| Match waiters to connections, grow HTTP/1.1 up to 4 | [`DoHConnectionPool.swift:98-113`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L98) | `endpoints` | `DoHEndpointState` |
| Open a connection through the factory | [`DoHConnectionPool.swift:115-125`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L115) | none | `DoHLinkFactory` |
| Shutdown | [`DoHConnectionPool.swift:57-66`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L57) | `endpoints` | none (never called in production) |

**Verdict.** One concept. Everything runs on one serial queue, which is why the classes are `@unchecked Sendable`.

## 4. Findings

### 4.1 Single responsibility

#### SRP-RES-01 `HTTPWire.swift` holds two protocols, a codec and shared policy
- **Severity:** Medium
- **Rules:** FR-11, FR-47
- **Where:** [`HTTPWire.swift:8-524`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L8)
- **Evidence:** 451 code lines in one file declare `DoHRequestTarget`, `DoHResponseValidation`, `DoHWireSession`, `HTTP2Frame`,
  `HTTP2FrameBuffer`, `HTTP2DoHConnection` (261 lines), `HTTP2DoHSession` and `HTTP1DoHSession` (142 lines). The HTTP/1.1 type
  shares only the request target and the response policy with the HTTP/2 types. The connection pool is not in this file, so
  the "pool mixed in" worry does not apply. `DoHWireSession` and `HTTP2DoHSession` are used only by tests
  ([`HTTPWireTests.swift:122`](../../../dns-resolver/Tests/DNSResolverTests/HTTPWireTests.swift#L122),
  [`BootstrapDoHTests.swift:136`](../../../dns-resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift#L136)).
- **Why it matters:** HTTP/1.1 framing and HTTP/2 flow control change for different reasons, and a reader looking for the
  response policy has to cross 400 lines of frame code. The hardest security code in the package (frame and header
  validation) is in the largest file.
- **Fix direction:** Split by protocol, not by size: `DoHWire.swift` (target, response policy, progress), `HTTP2Wire.swift`
  (frame, buffer, connection) and `HTTP1Wire.swift` (the session). Delete `DoHWireSession` and `HTTP2DoHSession` from
  production and let the tests drive `HTTP2DoHConnection`, as the pool does.

#### SRP-RES-02 `HTTP2DoHConnection.handle` decodes nine frame types inline
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** [`HTTPWire.swift:217-314`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L217)
- **Evidence:** 94 code lines with a switch whose cases each parse fields. Big-endian words are assembled by hand at
  [`HTTPWire.swift:230-231`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L230), `245`, `255-256` and `268`, for
  example:
  ```swift
  let lastStream = UInt32(frame.payload[0] & 0x7f) << 24 | UInt32(frame.payload[1]) << 16 | UInt32(frame.payload[2]) << 8 | UInt32(frame.payload[3])
  let code = UInt32(frame.payload[4]) << 24 | UInt32(frame.payload[5]) << 16 | UInt32(frame.payload[6]) << 8 | UInt32(frame.payload[7])
  ```
- **Why it matters:** Half of the function names steps and half shifts bits. A fix to one frame type (for example GOAWAY
  handling, where the unprocessed-stream rule decides retry) means reading all nine.
- **Fix direction:** Keep `handle` as the dispatch and move each frame type to its own private method (`settings`, `ping`,
  `windowUpdate`, `goAway`, `resetStream`, `headers`, `continuation`, `data`). Replace the shifts with one
  `UInt32(bigEndian:)` reader on the payload. `HTTP1DoHSession.step` (49 lines) stays whole: it is a switch with one case
  per framing phase, each case 3 to 9 lines.

#### SRP-RES-03 One "exactly-once exchange with a deadline" is written three times
- **Severity:** Medium
- **Rules:** FR-04, FR-39
- **Where:** [`NetworkTransport.swift:36-151`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L36),
  [`HTTPSTransport.swift:160-212`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L160),
  [`DoHConnectionPool.swift:142-158`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L142)
- **Evidence:** Each holds `continuation`, `outcome: Result<Data, Error>?`, a `DispatchWorkItem` timer and a `finish` that
  starts with `guard outcome == nil`. The entry point of each also checks for an outcome set before it starts
  (cancel-before-start).
  ```swift
  func finish(_ result: Result<Data, Error>) {
      guard outcome == nil else { return }
      outcome = result; timer?.cancel(); timer = nil
  ```
- **Why it matters:** This is the core of cancellation and deadline correctness for every upstream query. A fix in one copy
  (for example a cancel race) must be repeated in two others, and the three can drift.
- **Fix direction:** One small primitive in the allow-listed primitives file: it owns the continuation, the outcome, the
  deadline and the cancel handler, and the three exchanges use it. This also closes part of FR-24 (CC-RES-08).

#### SRP-RES-04 `Model.swift` is a grab bag
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`Model.swift:5-98`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L5)
- **Evidence:** Eight declarations in one file named `Model`: the error taxonomy, the endpoint with its validation, the
  transport port, the evidence records, DNS message validation (`DNSValidation`) and the stream decoder (`DNSFrameDecoder`).
- **Why it matters:** The name hides the port and the validation, which are the two most reused pieces.
- **Fix direction:** One file per concept: `ResolverError.swift`, `ResolverEndpoint.swift`, `DNSExchangeTransport.swift`,
  `DNSValidation.swift`, `DNSFrameDecoder.swift`.

#### SRP-RES-05 `HTTPSTransport.swift` holds the whole URLSession path and `HTTPSBootstrap.swift` holds `NWDoHLink`
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`HTTPSTransport.swift:64-212`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L64),
  [`HTTPSBootstrap.swift:13-85`](../../../dns-resolver/Sources/DNSResolver/HTTPSBootstrap.swift#L13)
- **Evidence:** `HTTPSDNSTransport` (50 lines, the router) shares its file with three URLSession types
  (`DoHSessionCache`, `DoHCachedSession`, `DoHURLExchange`, 150 lines). `HTTPWire.swift:6` still names
  `HTTPSBootstrap.swift` as "the connection driver" that owns sockets, deadlines and trust, but that file now holds only the
  link. The README is out of date in the same way (CC-RES-06).
- **Why it matters:** Two ways to reach a resolver (URLSession and the bootstrap link) read as one.
- **Fix direction:** `URLSessionDoH.swift` for the three session types, `NWDoHLink.swift` for the link and its factory.

### 4.2 Open/closed

#### OCP-RES-01 A new transport protocol touches 20 protocol checks in 3 files
- **Severity:** Medium
- **Rules:** FR-13, FR-14
- **Where:** [`Model.swift:20-33`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L20),
  [`NetworkTransport.swift:18-32`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L18), `49-69`, `103-107`,
  `126`, `138`, [`HTTPSTransport.swift:46`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L46)
- **Evidence:** `kind ==` or `case .udp/.tcp/.tls/.quic/.https` appear on 20 lines (one five-case switch and 15 comparisons). The default port, the pin rule, the
  parameters, the send framing, the receive path, the retransmit, the DoQ ID zeroing and the TCP fallback each decide on
  `kind`. Outside the package, `ResolverProtocol(rawValue:)` is also mapped in
  [`DNSProxySettings.swift:221`](../../../filter-platform/DNSProxySettings.swift#L221) and
  [`DNSProxyTelemetry.swift:91`](../../../filter-platform/DNSProxyTelemetry.swift#L91).
- **Why it matters:** Adding a protocol (for example DoH3) means finding every site by reading. A missed site compiles
  because most are `if` comparisons, not exhaustive switches.
- **Fix direction:** One descriptor per protocol (default port, allowed fields, how to build the exchange) selected once from
  `ResolverProtocol`, with exhaustive switches only in that table.

#### OCP-RES-02 `DoHPooledConnection.Phase` is switched with `default:` in four places
- **Severity:** Low
- **Rules:** FR-13
- **Where:** [`DoHConnectionPool.swift:184`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L184), `204`, `230`, `246`
- **Evidence:** `Phase` is a private four-case enum (`connecting, http1, http2, closed`). Line 230 sends everything that is
  not `.http2` down the HTTP/1.1 path, including `.connecting` and `.closed`.
- **Why it matters:** A fifth phase (for example a draining HTTP/2 phase) would silently take the HTTP/1.1 branch in
  `submit`.
- **Fix direction:** List the cases. The `.http1` branch becomes explicit and the others state their own behaviour.

#### OCP-RES-03 `ResolverProtocol` and `ResolverEndpoint` are persisted-shaped values with no unknown case and a synthesized decoder
- **Severity:** Low
- **Rules:** FR-15, FR-23
- **Where:** [`Model.swift:8-38`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L8)
- **Evidence:** Both are `Codable`. The raw-value enum has no `unknown`. `ResolverEndpoint` has a validating `init` but the
  decoder is synthesized and skips it, so `validate()` (line 38) re-runs the initialiser and every transport must remember
  to call it (`NetworkTransport.swift:17`, `HTTPSTransport.swift:45`). No golden test pins the encoded shape.
- **Why it matters:** A decoded endpoint with port 0 or a URL on another host is representable until the first exchange.
- **Fix direction:** One validating `init(from:)` that uses the same path as the initialiser, an `unknown(raw)` case at the
  boundary, and a golden round-trip test.

### 4.3 Liskov substitution

#### LSP-RES-01 `HTTPSDNSTransport` is a partial conformer and no contract suite runs across transports
- **Severity:** Medium
- **Rules:** FR-19
- **Where:** [`Model.swift:59-61`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L59),
  [`HTTPSTransport.swift:46`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L46),
  [`NetworkTransport.swift:18`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L18)
- **Evidence:** `FailoverResolver(transport: HTTPSDNSTransport())` throws `invalidEndpoint` for any UDP endpoint, while
  `NetworkDNSTransport` accepts all kinds. The protocol says nothing about which endpoints a conformer must serve. The only
  other conformer is `ScriptedTransport`, private in [`ResolverTests.swift:8`](../../../dns-resolver/Tests/DNSResolverTests/ResolverTests.swift#L8).
  Behaviours that every transport should share are checked ad hoc per transport (timeout error, cancellation error, ID
  restoration, invalid endpoint).
- **Why it matters:** A change that makes DoQ return a different error for timeouts is invisible to the failover code and to
  the proxy's error mapping until a user hits it.
- **Fix direction:** Either make `DNSExchangeTransport` mean "serves every kind" and have one router type, or declare the
  supported kinds on the protocol. Run one parameterised contract suite over `NetworkDNSTransport`, `HTTPSDNSTransport`
  and a scripted double.

#### LSP-RES-02 Cancellation has two representations
- **Severity:** Low
- **Rules:** FR-37
- **Where:** [`NetworkTransport.swift:91`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L91), `99`,
  [`HTTPSBootstrap.swift:50`](../../../dns-resolver/Sources/DNSResolver/HTTPSBootstrap.swift#L50), [`DNSProxyCore.swift:226`](../../../filter-platform/DNSProxyCore.swift#L226)
- **Evidence:** A cancelled task throws `CancellationError` (line 99) while a cancelled `NWConnection` state yields
  `ResolverError.cancelled` (line 91). The proxy tests for both.
- **Why it matters:** Each caller must know both. A caller that handles only one logs a cancelled query as a failure.
- **Fix direction:** Map to one outcome at the transport boundary and keep it out of `ResolverError`.

### 4.4 Interface segregation

#### ISP-RES-01 `ResolverEndpoint` is one struct for five protocols
- **Severity:** Medium
- **Rules:** FR-05, FR-23
- **Where:** [`Model.swift:9-47`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L9)
- **Evidence:** Seven stored fields (`kind`, `host`, `port`, `serverName`, `url`, `spkiSHA256`, `bootstrapAddress`), of which
  `url` applies to DoH only, `bootstrapAddress` to DoH only, `serverName` to DoT and DoQ only and `spkiSHA256` to three
  kinds. Nine `guard` statements in the initialiser reject the invalid combinations at runtime.
  ```swift
  if kind == .udp || kind == .tcp { guard serverName == nil else { throw ResolverError.invalidEndpoint } }
  ```
- **Why it matters:** Invalid combinations are representable, and every new field adds a rule.
- **Fix direction:** An enum of per-protocol configurations (`udp(host,port)`, `tls(host,port,serverName,pin)`,
  `https(url,pin,bootstrap)`) so that the type admits only valid endpoints.

#### ISP-RES-02 Test-only and evidence members ship in production
- **Severity:** Medium
- **Rules:** FR-28, FR-36, FR-47
- **Where:** [`Model.swift:48-58`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L48),
  [`HTTPSTransport.swift:20-38`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L20),
  [`NetworkTransport.swift:11`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L11),
  [`HTTPWire.swift:79`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L79), `137`, `359-378`,
  [`HPACK.swift:150-151`](../../../dns-resolver/Sources/DNSResolver/HPACK.swift#L150)
- **Evidence:** No production caller uses `exchangeWithEvidence`, `DNSExchangeEvidence` or `DNSWireExchange` (public, only
  tests read them). `closeConnections()` has 0 production uses and 30 test uses. Three internal initialisers on
  `HTTPSDNSTransport` and one on `NetworkDNSTransport` exist for tests. `HTTP2DoHSession`, `DoHWireSession`,
  `HTTP2DoHConnection.outstanding` and `HPACKDecoder.dynamicTableSize` and `dynamicEntryCount` are used by tests only.
  `HTTP2FrameBuffer.bufferedByteCount` has no use at all.
- **Why it matters:** Public surface that nobody consumes is surface to keep stable, and the test initialisers are the entry
  to the test-anchor trust branch (DIP-RES-03).
- **Fix direction:** Move test-only members to a test-support target or `package` access, delete `bufferedByteCount`. Decide
  whether the evidence records are a feature. If yes, a consumer should use them. If not, remove them.

### 4.5 Dependency inversion

#### DIP-RES-01 Default arguments build live transports
- **Severity:** Medium
- **Rules:** FR-30
- **Where:** [`FailoverResolver.swift:13`](../../../dns-resolver/Sources/DNSResolver/FailoverResolver.swift#L13),
  [`DNSProxyCore.swift:29`](../../../filter-platform/DNSProxyCore.swift#L29), [`DNSProxyProvider.swift:201`](../../../filter-platform/DNSProxyProvider.swift#L201)
- **Evidence:**
  ```swift
  public init(transport: any DNSExchangeTransport = NetworkDNSTransport(), secondaryDelay: TimeInterval = 0.2) throws {
  ```
  The DNS proxy's `ResolverUpstream` repeats it (`transport: any DNSExchangeTransport = NetworkDNSTransport()`,
  [`DNSProxyCore.swift:29`](../../../filter-platform/DNSProxyCore.swift#L29)) and its only production caller passes no transport
  ([`DNSProxyProvider.swift:201`](../../../filter-platform/DNSProxyProvider.swift#L201)), so no composition root builds the
  production transport. The default is the production wiring.
- **Why it matters:** The type that races the primary against the secondary (pure logic) quietly constructs sockets and
  the shared pools, and a caller that forgets to inject one gets live network access in a test.
- **Fix direction:** Make `transport` a required parameter and build `NetworkDNSTransport` once in the provider's
  composition root.

#### DIP-RES-02 Two process-wide static pools sit behind every default transport
- **Severity:** Medium
- **Rules:** FR-31, FR-30
- **Where:** [`HTTPSTransport.swift:15-17`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L15)
- **Evidence:**
  ```swift
  private static let sharedPool = DoHConnectionPool(factory: NWDoHLinkFactory(verification: TLSVerificationContext(), applicationProtocols: ["h2", "http/1.1"]))
  private static let sharedSessions = DoHSessionCache(configurationFactory: { .ephemeral }, verification: TLSVerificationContext())
  public init() { verification = TLSVerificationContext(); pool = Self.sharedPool; sessions = Self.sharedSessions }
  ```
  The comment says callers that build a transport per query still reuse connections. `NetworkDNSTransport.init` builds an
  `HTTPSDNSTransport()` and so reaches the same statics. `closeConnections` and `DoHConnectionPool.closeAll` have no
  production caller, so connections are never closed on shutdown or on a profile change. Tests that call
  `HTTPSDNSTransport()` ([`BootstrapDoHTests.swift:308`](../../../dns-resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift#L308))
  share state with every other test in the process.
- **Why it matters:** Hidden state that outlives the object that "owns" it, with no way to reset it.
- **Fix direction:** One `DoHConnections` value (pool and session cache) built by the composition root and passed to the
  transports. Callers that built a transport per query build it once.

#### DIP-RES-03 The production trust check contains a test-anchor branch
- **Severity:** Medium
- **Rules:** FR-32, FR-36
- **Where:** [`TLSAuthentication.swift:54-80`](../../../dns-resolver/Sources/DNSResolver/TLSAuthentication.swift#L54)
- **Evidence:**
  ```swift
  if let roots = testAnchorsDER {
      let anchors = roots.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
      guard !anchors.isEmpty, anchors.count == roots.count,
            SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
            SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else { return false }
  ```
  `testAnchorsDER` and `testVerifyDate` are stored fields of the production struct. The README says custom anchors are
  reachable only through internal test constructors. That holds today (checked: no public initialiser sets them).
- **Why it matters:** The function that decides whether a resolver is who it claims to be carries a path that replaces the
  trust anchors and the verification date. A future public initialiser, or a refactor that widens access, would turn it into
  a bypass.
- **Fix direction:** A `ServerTrustEvaluating` port owned by the transports. The production adapter evaluates system anchors
  and the optional pin. The test adapter lives in test support and carries the anchors and the date.

#### DIP-RES-04 No clock: deadlines and timers use real time
- **Severity:** Medium
- **Rules:** FR-33, FR-49
- **Where:** [`FailoverResolver.swift:22`](../../../dns-resolver/Sources/DNSResolver/FailoverResolver.swift#L22), `35`, `38`, `40`,
  [`NetworkTransport.swift:19`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L19), `27`, `85`, `116`,
  [`HTTPSTransport.swift:127`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L127), `176`,
  [`DoHConnectionPool.swift:77`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L77), `129`
- **Evidence:** `DispatchTime.now().uptimeNanoseconds` (4 reads), `Task.sleep` as a deadline and as the secondary delay, and
  `asyncAfter` for the request timeout, UDP retransmit and idle close. The failover tests wait 5 to 500 ms of real time
  (`ScriptedTransport.reply(milliseconds:)`).
- **Why it matters:** Race and deadline behaviour is the heart of `FailoverResolver`, and it can only be tested with real
  sleeps (TST-RES-01).
- **Fix direction:** One scheduler port (`now`, `sleep(until:)`, `after(_:)`) with a live and a test implementation, used
  by the one-shot primitive of SRP-RES-03.

### 4.6 Clean code

#### CC-RES-01 52 production lines exceed 160 characters
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** [`Model.swift:26`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L26) (318),
  [`NetworkTransport.swift:11`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L11) (266),
  [`Model.swift:6`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L6) (259),
  [`HTTPSTransport.swift:144`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L144) (254),
  [`HTTPWire.swift:401`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L401) (247),
  [`HTTPWire.swift:454`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L454) (244),
  [`HTTPWire.swift:330`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L330) (224)
- **Evidence:** 52 of 1,801 production lines (`awk 'length>160'`: `HTTPWire.swift` 22, `HTTPSTransport.swift` 11,
  `DoHConnectionPool.swift` 6, `Model.swift` 6, `NetworkTransport.swift` 4, `FailoverResolver.swift` 2,
  `HTTPSBootstrap.swift` 1) and 162 across the package including tests. In all, 199 production lines pass 120 characters. The code is
  also dense: several statements per line, `guard` chains of six conditions on one line (`Model.swift:26`).
- **Why it matters:** A security-validation chain on one 318-character line is hard to review and hard to diff.
- **Fix direction:** Break the lines when the owning function is touched. Do not reformat unrelated code.

#### CC-RES-02 One stringly error case stands for dozens of failures, and causes are lost
- **Severity:** Medium
- **Rules:** FR-37
- **Where:** [`Model.swift:6`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L6),
  [`HTTPWire.swift:132`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L132),
  [`FailoverResolver.swift:61-63`](../../../dns-resolver/Sources/DNSResolver/FailoverResolver.swift#L61),
  [`DoHConnectionPool.swift:282`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L282)
- **Evidence:** `ResolverError.transport(String)` carries 47 different HTTP/2 and HTTP/1.1 protocol messages
  (`Self.failure("...")`), 8 `String(describing: error)` renderings of Network errors and URLSession domain and code text.
  The pool's retry decision matches on the case (`if case ResolverError.transport = error, ... served > 0 || unprocessed`),
  so a protocol violation, a reset and a trust failure all take the same path. `FailoverResolver` replaces both endpoints'
  causes with `allResolversFailed`, so a primary pin failure plus a secondary timeout is reported as "all resolvers failed".
- **Why it matters:** The proxy shows the user one of a handful of messages. The real cause (a bad pin, a handshake
  failure, a reset) is kept as free text in an error nobody switches on.
- **Fix direction:** A closed set of transport failure kinds (connect, trust, pin, protocol violation, reset, closed, timeout)
  with the text kept for the log only, and `allResolversFailed` carrying the two causes.

#### CC-RES-03 Literal durations and sizes in logic
- **Severity:** Low
- **Rules:** FR-43
- **Where:** [`NetworkTransport.swift:12`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L12) `15`,
  [`HTTPSTransport.swift:40`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L40) `43`,
  [`FailoverResolver.swift:14`](../../../dns-resolver/Sources/DNSResolver/FailoverResolver.swift#L14) `18`,
  [`Model.swift:76`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L76)
- **Evidence:** The default query timeout `5` is written in five places and the limit `60` in four (including
  `HTTPSTransport.swift:112`). `65_535` and `65_537` appear on 6 lines beside the named `DoHResponseValidation.maximumBody`.
  `16_384` appears on 7 lines under five meanings (frame size, header list, query, HTTP/1.1 head, receive buffer). Some values
  are named well (`defaultIdleTimeout`, `maximumHTTP1Connections`, `udpRetransmitInterval`, `concurrencyCap`).
- **Why it matters:** A change to the query budget must find five defaults. Two values that should stay equal (the DoH body
  cap in the URLSession path and in the wire path) are separate literals.
- **Fix direction:** A `ResolverPolicy` of named constants with units (`Duration`), used by both DoH paths and the DNS
  framing.

#### CC-RES-04 `try?` without a stated reason
- **Severity:** Low
- **Rules:** FR-38
- **Where:** [`Model.swift:64`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L64), `71`,
  [`FailoverResolver.swift:45`](../../../dns-resolver/Sources/DNSResolver/FailoverResolver.swift#L45), `50`,
  [`TLSAuthentication.swift:75`](../../../dns-resolver/Sources/DNSResolver/TLSAuthentication.swift#L75),
  [`HTTPWire.swift:165`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L165)
- **Evidence:** Six `try?` sites (the brief's seventh match is `entry?.unregister` at `HTTPSTransport.swift:208`, not a
  `try?`). `Model.swift:64` and `71` map the failure to `invalidQuery` or `responseMismatch` on the next line, which is
  fine. The two in `FailoverResolver` fold an invalid response into "primary failed" and lose the reason. The one in
  `TLSAuthentication.swift` fails closed (`return false`) but loses the parse error. `HTTPWire.swift:165` discards a
  `flush` error in `cancel`.
- **Why it matters:** Mostly harmless today. The failover case is how CC-RES-02 loses the cause.
- **Fix direction:** Add a same-line reason where the failure is harmless, and carry the error in the failover case.

#### CC-RES-05 Six force-unwraps that rest on a convention
- **Severity:** Low
- **Rules:** FR-41
- **Where:** [`DoHConnectionPool.swift:228`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L228), `242`, `252`, `254`,
  [`NetworkTransport.swift:71`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L71),
  [`HTTPWire.swift:261`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L261)
- **Evidence:** `h2!` four times, each guarded by `phase == .http2` but not by the type. `NWEndpoint.Port(rawValue:)!`
  relies on `validate()` having run. `streams.removeValue(forKey: id)!` follows a key list read one line earlier.
- **Why it matters:** The invariants hold, but they are enforced by convention.
- **Fix direction:** Carry the connection in the `.http2` case (`case http2(HTTP2DoHConnection)`) so the unwrap disappears.

#### CC-RES-06 Comments and docs have drifted
- **Severity:** Low
- **Rules:** FR-45
- **Where:** [`HTTPWire.swift:6`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L6),
  [`NetworkTransport.swift:111-113`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L111),
  [`FailoverResolver.swift:8`](../../../dns-resolver/Sources/DNSResolver/FailoverResolver.swift#L8), `README.md`
- **Evidence:** `HTTPWire.swift:6` names `HTTPSBootstrap.swift` as the connection driver. `NetworkTransport.swift:111-113`
  tells an incident ("frequent through a virtual machine's NAT resolver ... cost the whole query budget").
  `FailoverResolver.swift:8` has "configured200ms". The README says no `WINDOW_UPDATE` is sent and that the HTTP/2 client
  is `HTTP2DoHSession` of about 200 lines, but `HTTP2DoHConnection` credits received DATA
  ([`HTTPWire.swift:299-304`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L299)). The package also tracks
  `checkpoint.json` and `WORKLOG.md` (its `Verification/*.log` files are ignored by git).
- **Why it matters:** The README's "deliberate limits" section now describes a limit that was removed.
- **Fix direction:** Rewrite the comments in the present tense, move the incident to a test name
  (`testALostUDPQueryIsSentAgainWithinTheDeadline` already pins it) and update the README.

#### CC-RES-07 `ResolverError` carries cases the code never throws
- **Severity:** Low
- **Rules:** FR-47
- **Where:** [`Model.swift:6`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L6)
- **Evidence:** `trustFailure`, `pinMismatch` and `invalidCertificate` (the last only from the DER parser, which the caller
  turns into `false`) are never thrown outside tests. See BUG-RES-01.
- **Why it matters:** The platform layer maps them, so readers assume they happen.
- **Fix direction:** Throw them (BUG-RES-01) or remove them.

#### CC-RES-08 `@unchecked Sendable` appears in four production files
- **Severity:** Low
- **Rules:** FR-24
- **Where:** [`DoHConnectionPool.swift:35`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L35), `133`, `142`, `160`,
  [`NetworkTransport.swift:36`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L36),
  [`HTTPSTransport.swift:64`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L64), `95`, `160`,
  [`HTTPSBootstrap.swift:13`](../../../dns-resolver/Sources/DNSResolver/HTTPSBootstrap.swift#L13)
- **Evidence:** Nine declarations. Each is confined to one serial `DispatchQueue` (the pool queue, the exchange queue or the
  session queue), so none is a data race today. `HTTPSTransport.swift:95` subclasses `NSObject` as a delegate on the
  cache's queue.
- **Why it matters:** The reason is documented once in a comment, not enforced by the type.
- **Fix direction:** Fold the three exchanges into the one-shot primitive (SRP-RES-03). The pool classes remain the only
  confined state and go into the allow-listed primitives file with their queue.

### 4.7 Tests

#### TST-RES-01 13 time-dependent sites and wall-clock assertions
- **Severity:** Medium
- **Rules:** FR-49
- **Where:** [`ResolverTests.swift:20`](../../../dns-resolver/Tests/DNSResolverTests/ResolverTests.swift#L20), `85`,
  [`TransportTests.swift:77`](../../../dns-resolver/Tests/DNSResolverTests/TransportTests.swift#L77),
  [`BootstrapDoHTests.swift:331`](../../../dns-resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift#L331), `339`, `380`, `386`,
  [`ConnectionReuseTests.swift:252`](../../../dns-resolver/Tests/DNSResolverTests/ConnectionReuseTests.swift#L252), `313`, `335`, `633`, `639`, `708`
- **Evidence:** Seven `Task.sleep`, three `Thread.sleep` and three `asyncAfter` (13 in all). `settle(_:)` is called 8 times
  with 0.1 to 0.8 seconds. Assertions compare elapsed wall time: `< 2`
  ([`BootstrapDoHTests.swift:334`](../../../dns-resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift#L334)), `< 5` (343),
  `< 2.5` ([`TransportTests.swift:169`](../../../dns-resolver/Tests/DNSResolverTests/TransportTests.swift#L169)) and `< 1` (188).
- **Why it matters:** These tests are slow and are the first to flake on a loaded machine. Several wait "long enough" for a
  background effect (idle close, server hang-up) instead of awaiting it.
- **Fix direction:** Use the clock port of DIP-RES-04, and await the pool's own completion (a closed link callback) instead
  of sleeping.

#### TST-RES-02 No contract suite across transports, and `catch {}` accepts any error
- **Severity:** Medium
- **Rules:** FR-19, FR-49
- **Where:** [`TransportTests.swift:145`](../../../dns-resolver/Tests/DNSResolverTests/TransportTests.swift#L145), `177`, `187`,
  [`ResolverTests.swift:86`](../../../dns-resolver/Tests/DNSResolverTests/ResolverTests.swift#L86)
- **Evidence:** There is one conformer of `DNSExchangeTransport` in tests (`ScriptedTransport`) and no suite that runs the
  same behaviours over it and over the real adapters. Four tests end in `catch {}`, so a DoT or DoQ failure of any kind
  passes (for example a pin mismatch, a bug in the verify block, or an unrelated crash-free error). One `DoHLink` fake
  (`ScriptedLink`) exists with no contract run against `NWDoHLink`.
- **Why it matters:** The "TLS does not downgrade to plaintext" and "DoQ honours the deadline" tests pass for the wrong
  reason if every connection fails (the work log records exactly this for the DoH bootstrap negatives).
- **Fix direction:** One parameterised suite for `DNSExchangeTransport` and one for `DoHLink`. Assert the typed error
  kind in every negative test.

#### TST-RES-03 Doubles are written several times and one agrees with the code by construction
- **Severity:** Medium
- **Rules:** FR-19, FR-04
- **Where:** [`TransportTests.swift:5`](../../../dns-resolver/Tests/DNSResolverTests/TransportTests.swift#L5) and
  [`ConnectionReuseTests.swift:552`](../../../dns-resolver/Tests/DNSResolverTests/ConnectionReuseTests.swift#L552) (two private
  `URLProtocol` fakes),
  [`TransportTests.swift:24`](../../../dns-resolver/Tests/DNSResolverTests/TransportTests.swift#L24) and
  [`BootstrapDoHTests.swift:42`](../../../dns-resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift#L42) (two loopback
  servers), [`ConnectionReuseTests.swift:213`](../../../dns-resolver/Tests/DNSResolverTests/ConnectionReuseTests.swift#L213)
  (`ScriptedLink`, a third server)
- **Evidence:** `ScriptedLink` implements an HTTP/2 and HTTP/1.1 server with the production `HTTP2FrameBuffer`,
  `HPACKDecoder` and `HPACKEncoder`. `LocalDoHServer` also parses requests with production frame and HPACK code (its own
  header says so). A mistake in the production codec is mirrored by the fake. The README names the Node interop test as
  "the only check that the h2 client agrees with a server we did not write".
- **Why it matters:** Most of the HTTP/2 pool tests would pass with a shared misreading of the RFC.
- **Fix direction:** One `ScriptedDoHNetwork` and one loopback server in a test-support target, with the server side
  written independently of the production codec where it matters (frames and HPACK encoding), and keep the Node interop test.

#### TST-RES-04 `ConnectionReuseTests.swift` holds five subjects, and names follow rounds
- **Severity:** Low
- **Rules:** FR-11, FR-49
- **Where:** [`ConnectionReuseTests.swift:17-731`](../../../dns-resolver/Tests/DNSResolverTests/ConnectionReuseTests.swift#L17)
- **Evidence:** 642 code lines, five `XCTestCase` classes (`HTTP2ConnectionTests`, `HTTP1KeepAliveTests`,
  `ConnectionPoolTests`, `URLSessionReuseTests`, `LoopbackReuseTests`) and four doubles in one file named for a feature
  round. `HPACKTests` sits in `HTTPWireTests.swift`. All tests use XCTest, not Swift Testing. 41 of 86 tests are in this file.
- **Why it matters:** The file name does not say what it pins, and the suite cannot be run by production type.
- **Fix direction:** By subject (not by size): `HTTP2DoHConnectionTests`, `HTTP1DoHSessionTests`,
  `DoHConnectionPoolTests`, `DoHSessionCacheTests`, a loopback integration file, and the doubles in test support.

#### TST-RES-05 Security-relevant paths with no test
- **Severity:** Medium
- **Rules:** FR-49
- **Where:** [`NetworkTransport.swift:73-78`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L73),
  [`TLSAuthentication.swift:7-51`](../../../dns-resolver/Sources/DNSResolver/TLSAuthentication.swift#L7),
  [`NetworkTransport.swift:124-132`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L124)
- **Evidence:** The SPKI pin on DoT and DoQ (`configureVerification`) is never exercised, positively or negatively. The only
  DoT and DoQ tests connect to plaintext peers. The README says so ("Still not verified: a successful authenticated
  DoT/DoQ exchange"). `SPKIFingerprint` and its DER reader have no direct test and no malformed-input test (truncated
  length, indefinite length, oversize). No test sends a wrong-ID datagram on UDP (BUG-RES-02).
- **Why it matters:** A pin is a promise to the user. The path that makes it for DoT is code nobody runs.
- **Fix direction:** A DoT loopback server on the test PKI with a good and a bad pin, plus a table of malformed DER
  inputs. Both are possible with the existing fixtures.

#### TST-RES-06 Tests depend on the environment
- **Severity:** Low
- **Rules:** FR-49
- **Where:** [`BootstrapDoHTests.swift:364-390`](../../../dns-resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift#L364),
  [`BootstrapDoHTests.swift:8-23`](../../../dns-resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift#L8)
- **Evidence:** The interop test looks for Node at three fixed paths and skips when it is missing (`XCTSkip`), so a CI
  machine without Node reports success. Tests open real loopback listeners (the README says a restricted run fails with
  EPERM) and import a PKCS12 identity. The verification date is hard-coded inside the 397-day window of the fixture
  certificate (`2026-10-28T12:00:00Z`), so regenerating the certificate means editing a constant.
- **Why it matters:** Skips hide missing coverage and the fixture has a date it silently depends on.
- **Fix direction:** Tag the loopback and Node tests as integration, report skips as warnings in CI, and derive the verify
  date from the fixture.

### 4.8 Defects

#### BUG-RES-01 Trust, pin and certificate failures surface as `transport` and never as typed errors
- **Verdict:** Confirmed
- **Severity:** Medium
- **Rules:** FR-37
- **Where:** [`Model.swift:6`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L6),
  [`TLSAuthentication.swift:61-79`](../../../dns-resolver/Sources/DNSResolver/TLSAuthentication.swift#L61),
  [`NetworkTransport.swift:73-78`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L73),
  [`HTTPSBootstrap.swift:28-31`](../../../dns-resolver/Sources/DNSResolver/HTTPSBootstrap.swift#L28),
  [`DNSProxyTelemetry.swift:101`](../../../filter-platform/DNSProxyTelemetry.swift#L101)
- **Evidence:** The verify blocks call `complete(context.evaluate(...))`, which returns only `Bool`. A `false` ends the
  handshake and Network.framework reports a failed state, which `NetworkExchange` and `NWDoHLink` map to
  `ResolverError.transport(String(describing: error))`. Nothing in the package throws `.trustFailure`, `.pinMismatch` or
  `.invalidCertificate`. The tests pin this:
  ```swift
  catch { guard case ResolverError.transport = error else { return XCTFail("unexpected \(error)") } }
  ```
  (`BootstrapDoHTests.swift:302`, `309` for an untrusted root and a name mismatch, `319` for a wrong pin.)
- **Trace:** A resolver with a wrong pin is configured, the proxy queries it, the verify block returns `false`, the link
  fails, the error is `transport`, and the proxy maps it to "resolver unreachable". The proxy's
  "resolver authentication failed" branch is unreachable for real failures.
- **Why it matters:** The user cannot tell a down resolver from a resolver that failed authentication (a possible
  interception). Telemetry and any "resolver authentication failed" alert are blind to the case they exist for. There is no
  downgrade: the query still fails closed.
- **Fix direction:** Let the verify block record why it refused (untrusted, wrong name, pin mismatch) in a box owned by the
  link, and map the resulting failure to the typed case. Flip the three tests to assert the kinds.

#### BUG-RES-02 One unmatched UDP datagram fails the whole exchange
- **Verdict:** Plausible
- **Severity:** Low
- **Rules:** FR-37
- **Where:** [`NetworkTransport.swift:126-132`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L126),
  [`NetworkTransport.swift:24`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L24)
- **Evidence:**
  ```swift
  guard let data, data.count <= 65_535 else { self.finish(.failure(ResolverError.oversizedMessage)); return }
  self.finish(.success(data))
  ```
  The first datagram received ends the exchange. Validation (transaction ID, question) runs afterwards in
  `exchangeWithEvidence`, where a mismatch throws `responseMismatch`.
- **Trace:** A datagram with the wrong transaction ID arrives before the real answer, `finish(.success(data))` ends the
  exchange, `DNSValidation.response` throws and the query fails although the right answer follows. The socket is
  connected, so only the resolver's address and port can deliver it, which limits this to a forged or misbehaving sender.
  Whether such a datagram can reach the socket depends on the network, so this cannot be settled from code.
- **Why it matters:** An on-path or confused resolver can turn a retransmit race into a denial of service. Failover then
  hides it when a secondary exists.
- **Fix direction:** Validate inside the receive path and keep waiting (until the deadline) when the datagram does not match.
  This is the usual stub-resolver rule.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Sans-I/O wire sessions | Bytes in, bytes out. Tests run frames one byte at a time and 16 protocol violations without a socket. | [`HTTPWire.swift:96`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L96), [`HTTPWireTests.swift:141`](../../../dns-resolver/Tests/DNSResolverTests/HTTPWireTests.swift#L141) |
| `DoHLink` and `DoHLinkFactory` ports with a scripted network | The pool is tested for retry, GOAWAY, idle and growth without a network. | [`DoHConnectionPool.swift:21-28`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L21), [`ConnectionReuseTests.swift:182`](../../../dns-resolver/Tests/DNSResolverTests/ConnectionReuseTests.swift#L182) |
| One serial queue for the pool, with the reason stated | All pool state is confined without locks, and callbacks arrive on that queue by contract. | [`DoHConnectionPool.swift:11`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L11), [`20`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L20) |
| Always-on verify block, name check and pin on every new connection | A connection is authenticated before any DNS byte is sent, and the pin compare is constant time. | [`HTTPSBootstrap.swift:28-31`](../../../dns-resolver/Sources/DNSResolver/HTTPSBootstrap.swift#L28), [`TLSAuthentication.swift:76`](../../../dns-resolver/Sources/DNSResolver/TLSAuthentication.swift#L76) |
| Strict DNS validation at every boundary | One-question queries only, transaction and question binding, truncation only where allowed. | [`Model.swift:62-77`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L62) |
| Structured-concurrency failover with an independent deadline | Child tasks live in a group, losers are cancelled, and the deadline is not delegated to the transport. | [`FailoverResolver.swift:20-25`](../../../dns-resolver/Sources/DNSResolver/FailoverResolver.swift#L20), [`ResolverTests.swift:89`](../../../dns-resolver/Tests/DNSResolverTests/ResolverTests.swift#L89) |
| One shared response policy for both DoH paths and both HTTP versions | 2xx only, no redirects, exact media type, 65,535 byte cap. | [`HTTPWire.swift:39-52`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L39) |
| HPACK decoder tested against the RFC vectors | The decoder is complete and bounded (list size, table size, Huffman padding). | [`HPACK.swift:113-237`](../../../dns-resolver/Sources/DNSResolver/HPACK.swift#L113), [`HTTPWireTests.swift:17`](../../../dns-resolver/Tests/DNSResolverTests/HTTPWireTests.swift#L17) |
| Bounded inputs everywhere | Message, frame, header, body and hostname sizes are checked before use. | [`Model.swift:84`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L84), [`HTTPWire.swift:83`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L83) |
| Typed `ResolverError` that is `Equatable` and `Sendable` | The shape is right and the proxy already switches on it exhaustively. | [`Model.swift:5`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L5), [`DNSProxyTelemetry.swift:97`](../../../filter-platform/DNSProxyTelemetry.swift#L97) |
| Test PKI with independent SPKI hash and a Node interop check | The only check that the h2 client agrees with a server written elsewhere. | [`Fixtures/README.md`](../../../dns-resolver/Tests/DNSResolverTests/Fixtures/README.md), [`BootstrapDoHTests.swift:391`](../../../dns-resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift#L391) |

## 6. Rule verdicts for this area

| Rule | Status | One-line evidence |
|---|---|---|
| FR-01 | Supported | No aggregate. Each type owns one connection or one query. |
| FR-02 | Supported | No type holds more than 12 stored properties. |
| FR-03 | Partial | Wire sessions only decide. The retry decision sits beside the I/O in `DoHPooledConnection.failed`. |
| FR-04 | Partial | Three copies of the one-shot exchange (SRP-RES-03). The platform keeps its own length-prefix framer. |
| FR-05 | Partial | `Phase` enums are good. `NetworkExchange` carries `outcome`, `continuation` and `timer` as three optionals. |
| FR-06 | Supported | Derived state (`isDraining`, `canAccept`) is computed. |
| FR-07 | Supported | Outcomes travel as `Progress`, `Outcome` and `Resolution` values. |
| FR-08 | N/A | No views. |
| FR-09 | Supported | Getters and predicates do not write. |
| FR-10 | N/A | No UI text. `transport(String)` text is debug detail (CC-RES-02). |
| FR-11 | Partial | `HTTPWire.swift`, `Model.swift`, `HTTPSTransport.swift` hold several concepts (SRP-RES-01, 04, 05). |
| FR-12 | N/A | No screens. |
| FR-13 | Partial | `default:` over `Phase` in four places (OCP-RES-02). Other `default:` sites switch on frame bytes and `NWConnection.State`. |
| FR-14 | Partial | Protocol facts are repeated on 20 lines (OCP-RES-01). |
| FR-15 | N/A | No JavaScript. |
| FR-16 | N/A | No refreshable sources. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | N/A | No reusable UI components. |
| FR-19 | Open | No contract suite for `DNSExchangeTransport` or `DoHLink` (LSP-RES-01, TST-RES-02). |
| FR-20 | N/A | No destructive calls. Failed reads are errors. |
| FR-21 | Supported | No protocol extension defaults. |
| FR-22 | N/A | No identifiable collections. `connectionKey` is a joined string of the connection facts. |
| FR-23 | Partial | `ResolverEndpoint` decodes without its validation and has no golden test (OCP-RES-03). |
| FR-24 | Open | Nine `@unchecked Sendable` declarations in four files (CC-RES-08). |
| FR-25 | N/A | No views. |
| FR-26 | Supported | Ports have one to three requirements. |
| FR-27 | N/A | No observable services. |
| FR-28 | Partial | No `[String: Any]` in production. Test and evidence members are public (ISP-RES-02). |
| FR-29 | N/A | No provider records. |
| FR-30 | Open | Default arguments build live transports (DIP-RES-01). |
| FR-31 | Open | Two static pools (DIP-RES-02). |
| FR-32 | Partial | Network and Security are used directly inside the adapter package. `DoHLink` is a port, the trust check is not (DIP-RES-03). |
| FR-33 | Open | No clock (DIP-RES-04). |
| FR-34 | Supported | Depends only on `PolicyCore` for `DNSWireParser`. Nothing depends upward. |
| FR-35 | N/A | This package is the provider adapter. |
| FR-36 | Partial | Test anchors and test initialisers compile into production (DIP-RES-03, ISP-RES-02). |
| FR-37 | Partial | Typed enum, but `transport(String)` for most failures, lost causes and unthrown cases (CC-RES-02, BUG-RES-01). |
| FR-38 | Partial | Six `try?` without a stated reason (CC-RES-04). |
| FR-39 | Supported | No sleep loops. Every task is in a task group or a work item owned by its exchange. |
| FR-40 | N/A | No persisted keys. Queue labels are literals. |
| FR-41 | Partial | `handle` 94 lines, `step` 49, 52 lines over 160 characters, six force-unwraps. |
| FR-42 | Partial | Names are clear. `HTTPSBootstrap.swift` and `Model.swift` do not say what they hold. |
| FR-43 | Partial | Five copies of the timeout default and several size literals (CC-RES-03). |
| FR-44 | N/A | No views. |
| FR-45 | Partial | Stale README and file references, one incident comment (CC-RES-06). |
| FR-46 | Partial | No user text. Request timeouts have five defaults, not one policy (CC-RES-03). |
| FR-47 | Partial | Evidence API, `HTTP2DoHSession`, `bufferedByteCount` and other test-only members (ISP-RES-02, CC-RES-07). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Open | XCTest, 13 timing sites, `catch {}`, doubles written several times (section 4.7). |

## 7. Proposed fix order for this area

1. **Characterization tests first** (closes the groundwork for TST-RES-02, TST-RES-05, BUG-RES-01, BUG-RES-02). Pin the
   current error kinds of authentication failures with `withKnownIssue` naming `BUG-RES-01`, pin the UDP wrong-ID
   behaviour as `BUG-RES-02`, and add the shared `DNSExchangeTransport` contract suite over `NetworkDNSTransport`,
   `HTTPSDNSTransport` and a scripted double with typed assertions in place of `catch {}`.
2. **Mechanical clean-up that cannot change behaviour** (CC-RES-03, CC-RES-04, CC-RES-06, OCP-RES-02, ISP-RES-02 deletions).
   Name the constants, list the `Phase` cases, delete `bufferedByteCount`, comment the harmless `try?` sites, fix the
   README and comments. Move test-only members to `package` access or test support.
3. **Make authentication failures typed** (BUG-RES-01, CC-RES-07, part of CC-RES-02). Record the verify block's reason, map
   it to `.trustFailure` or `.pinMismatch`, flip the three tests, let `allResolversFailed` carry both causes.
4. **Validate UDP datagrams in the receive path** (BUG-RES-02, TST-RES-05 part). Keep waiting on a mismatch until the
   deadline.
5. **One-shot primitive and clock port** (SRP-RES-03, DIP-RES-04, CC-RES-08, TST-RES-01). Build the primitive and the
   scheduler, port the three exchanges, then replace the 13 timing sites with the test clock.
6. **File splits by responsibility** (SRP-RES-01, SRP-RES-02, SRP-RES-04, SRP-RES-05, TST-RES-04). `HTTP2Wire`, `HTTP1Wire`,
   `DoHWire`, one file per concept for `Model.swift`, `URLSessionDoH`, `NWDoHLink`, and split the test file by subject with
   one set of doubles (TST-RES-03). Extract the per-frame methods of `handle` in the same change that moves it.
7. **Remove global state and default arguments** (DIP-RES-01, DIP-RES-02, DIP-RES-03). `DoHConnections` built by the
   composition root, required `transport` parameter, and the `ServerTrustEvaluating` port with the test anchors in test
   support. Coordinate with the platform module for the provider's composition root.
8. **Endpoint and protocol redesign** (ISP-RES-01, OCP-RES-01, OCP-RES-03, LSP-RES-01, LSP-RES-02). An enum of per-protocol
   endpoints with one validating decoder and a golden test, one descriptor per protocol, one router type, and the DoT/DoQ
   pin tests (TST-RES-05) before the switch tables move.

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `dns-resolver/Sources/DNSResolver/HTTPWire.swift` | file | 451 | split planned | Two protocols and shared policy: `DoHWire.swift` (target, response policy), `HTTP2Wire.swift` (frame, buffer, connection) and `HTTP1Wire.swift` (session), split by protocol (SRP-RES-01). |
| `dns-resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP2DoHConnection.handle` (line 217) | 94 | split planned | A frame dispatcher that also decodes nine frame types: keep the dispatch and move each frame type to its own method with one big-endian reader (SRP-RES-02). |
| `dns-resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP1DoHSession.step` (line 432) | 49 | one concept | A state-machine switch with one case per framing phase (head, fixed, chunk size, chunk data, trailers, until close), 3 to 9 lines each, so it reads top to bottom as the HTTP/1.1 message grammar. |
| `dns-resolver/Tests/DNSResolverTests/ConnectionReuseTests.swift` | file | 642 | split planned | Five test classes for five production types plus four doubles. Split by subject and move the doubles to test support (TST-RES-04, TST-RES-03). |
| `dns-resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP2DoHConnection` type | 261 | one concept | The sans-I/O state of one HTTP/2 client connection (streams, windows, GOAWAY, header blocks) is one type under 300 lines. Only `handle` changes. |
| `dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift` | file | 262 | one concept | Below the threshold. Pool, state, request and pooled connection form one subsystem and change together. |
