# DNS resolver transports

This standalone Swift package implements DNS transports and primary/secondary selection. It does not change macOS DNS, intercept traffic, install an extension, or connect itself to the policy daemon.

## Implemented

- `NetworkDNSTransport`: connected UDP, DNS-over-TCP, DNS-over-TLS, and DNS-over-QUIC using the actual installed Network.framework APIs.
- `HTTPSDNSTransport`: RFC8484 POST, exact DNS media type, bounded response, no cookies or cached credentials, redirects rejected, no permissive TLS trust callback. Without a bootstrap address it uses URLSession (the URL host is resolved by system DNS). With `ResolverEndpoint.bootstrapAddress` it connects to that numeric IP through Network.framework and speaks HTTP/2 (or HTTP/1.1) itself; see "DoH bootstrap" below.
- `ResolverEndpoint`: validated explicit protocol, host, port, optional authenticated server name for DoT/DoQ, HTTPS URL for DoH and, for DoH only, an optional numeric `bootstrapAddress`. IPv4/IPv6 or ASCII ACE hostnames are accepted. A custom URL cannot silently select an HTTP or credential-bearing endpoint.
- `FailoverResolver`: starts the primary immediately; starts the explicitly supplied secondary when primary transport/validation fails or after the configured delay (default 200 ms). The first valid response wins; losing operations are cancelled. An overall monotonic timeout bounds the complete operation, including fallback.
- Strict DNS transaction, opcode and complete question matching through `PolicyCore.DNSWireParser`. Standard one-question queries only; TSIG/additional non-OPT records and multi-response AXFR/IXFR are explicitly unsupported.
- UDP truncation triggers a TCP retry to the same host/port only after a well-formed matching truncated response. The remaining original deadline is preserved. Malformed truncated messages are rejected rather than used as data.
- TCP/DoT/DoQ use bounded two-byte DNS length framing, including fragmented headers. DoQ uses ALPN `doq`, a fresh bidirectional stream for each question, zero wire message ID and stream FIN; a response must finish with precisely one complete DNS message.
- TLS/QUIC retain platform certificate/hostname validation. No code disables certificate verification, accepts an arbitrary certificate, or retries an encrypted endpoint in plaintext.

Mixing an encrypted primary with an unencrypted secondary is possible only when the caller explicitly configures that secondary; no unencrypted secondary is invented by this package. Valid DNS error responses such as NXDOMAIN/REFUSED are returned as DNS answers rather than silently bypassed through another server.

## Wire evidence versus app-facing response

The convenience `exchange` returns a response with the original app-facing transaction ID. DoH and DoQ send ID zero upstream. `exchangeWithEvidence` on both real concrete transports preserves `DNSWireExchange` records containing exact upstream DNS message bytes before ID restoration, plus the normalized app-facing response. UDP-to-TCP fallback retains both attempts. One DoT exception: a question whose transaction ID is already in use on the shared connection goes out with another one, and the record shows the question's own.

These records contain DNS message bodies, not packet captures, HTTP headers, TLS ciphertext or proof of application attribution. Do not hash the normalized response and call it the original upstream wire response. The DNS proxy must bind the actual process/network/resolver scope and record bytes at the appropriate observed or emitted boundary. This module does not claim DNSSEC validation or authenticate plaintext UDP responses against an active on-path attacker.

## DoH bootstrap

**Problem.** URLSession resolves the URL's host through system DNS, and there is no public way to say "connect to this address, but use this name for SNI, certificate validation and the HTTP authority". A resolver configured by name therefore needed a working system resolver for its first lookup, which defeats the point of encrypted DNS and fails when the proxy is the thing being bootstrapped.

**What is implemented.** `ResolverEndpoint(kind: .https, host: <URL host>, url:, bootstrapAddress: "192.0.2.7")` (numeric IPv4/IPv6 only; rejected for non-DoH kinds and for a URL host that is itself an address). `HTTPSDNSTransport` then:

- opens an `NWConnection` to the address and the URL's port;
- sets the TLS server name (SNI) to the URL's host, installs an explicit verify block that evaluates the chain with an SSL policy for that host name (system anchors) and, when configured, the SPKI pin on the same chain, and offers ALPN `h2` then `http/1.1`;
- sends `:authority` / `Host` = the URL's host (plus `:port` when it is not 443), never the address;
- keeps the existing response policy: 2xx only, redirects refused, exact `application/dns-message`, 65535-byte cap, wire ID zero.

Failure to authenticate the name fails the connection before any DNS bytes are sent (tested). The URLSession path is unchanged and still used when no bootstrap address is set.

**Choice: HTTP/2 with HTTP/1.1 fallback, hand-written.** Options considered:

1. *URLSession with a custom `URLProtocol` or resolver override.* Not possible: `URLProtocol` subclasses still sit above name resolution, and Apple offers no connect-to override.
2. *HTTP/1.1 only over Network.framework.* Far simpler, but RFC 8484 section 5.2 calls HTTP/2 "the minimum RECOMMENDED version of HTTP for use with DoH". HTTP/1.1 is kept as the fallback for servers that do not negotiate `h2`, not as the design target.
3. *Network.framework with ALPN `h2` and a minimal HTTP/2 client.* Chosen. The client is a sans-I/O state machine (`HTTP2DoHConnection` in `HTTP2Wire.swift`) of about 300 lines plus HPACK (`HPACK.swift`). It sends the connection preface, SETTINGS (push disabled, header list capped at 16 KiB) and one HEADERS + DATA request on stream 1 without waiting for the server's SETTINGS, acknowledges SETTINGS and PING, handles padded and continued header blocks, informational and trailer HEADERS, RST_STREAM and GOAWAY, and rejects PUSH_PROMISE, frames over 16384 bytes, interleaved header blocks, a missing `:status`, a body over 65535 bytes and any content-length mismatch. HPACK is complete on the decode side (static and dynamic tables, size updates, Huffman strings with padding checks) because servers choose how to encode responses; the encoder emits only literals without indexing, so no encoder state exists.
4. *A third-party HTTP/2 library.* Rejected: the dependency would be larger than the code it replaces.

**Deliberate limits** (all fail with a `ResolverError`, none is silent): queries over 16384 bytes are refused on this path (one DATA frame); no `WINDOW_UPDATE` is sent because a response is capped at 65535 bytes, exactly the default window, so a server that pads DATA frames heavily could stall until the deadline; a single bootstrap address (no happy-eyeballs across A and AAAA); `.waiting` connection states (for example connection refused) fail the exchange immediately instead of waiting for the network.

**Where the bootstrap address comes from.** The caller. The app's `DNSResolverChoice.effectiveBootstrap` (user entry or the preset's published address) is mapped by `deployment/Sources/DNSSettingsConversion.swift`. Nothing here resolves a name to find the bootstrap address.

## Connection reuse

### DoT and DoQ

`DNSConnectionPool` keeps one connection per server (RFC 7858 section 3.4, RFC 9250 section 5.5). Each server's questions all go over it, several at a time: over DoT they are told apart by transaction ID, over DoQ each has its own stream (`DNSLinks.swift`).

- A connection is opened when a question needs it and closed after 30 s without one. Nothing is sent to keep it open.
- A server may close at any moment. A question that was on the connection then is asked again on a new one inside its original deadline: once, or up to three times if the lost connection had answered something, because some servers close after each answer. A connection that fails before it was ready is not tried again.
- A question that is cancelled because the other resolver answered first lets the handshake finish (5 s at most), so the next question finds the connection ready. Without this, a server whose handshake takes longer than the 200 ms head start would never be used.
- If nothing came back for 3 s after a question, the next one gets a new connection and the waiting ones move along.
- `NetworkDNSTransport.networkChanged()` moves the questions in flight to new connections, and a connection that sat idle longer than 30 s while the Mac slept is not used again.
- Connections are shared only between equal host, port, server name and SPKI pin, and each new one is authenticated like the first.
- Network.framework does not report it when a DoQ server closes the connection. It only shows a stream opened by the server. A DNS server must not open one, so it counts as the end of the connection.

### DoH

Every DoH query used to open a new TLS connection (a fresh `URLSession` per query, or a fresh `NWConnection` with `Connection: close` on the bootstrap path), leaving a TIME_WAIT socket per query. Now each resolver endpoint keeps its connection (`HTTPSDNSTransport`; `NetworkDNSTransport` holds one transport for DoH instead of building one per call):

- **Bootstrap path** (`DoHConnectionPool.swift`): HTTP/2 multiplexes concurrent queries as streams of one connection (`HTTP2DoHConnection` in `HTTP2Wire.swift`, one method per frame type: server concurrency limit, connection send window, GOAWAY, credit for received DATA). HTTP/1.1 uses keep-alive and up to 4 connections, opening another only while the others are busy; a `Connection: close` reply or HTTP/1.0 is not reused.
- **URLSession path** (no bootstrap address): one long-lived session per endpoint (`DoHSessionCache` in `HTTPSTransport.swift`), so URLSession reuses/multiplexes its connection.
- Idle connections and sessions close after 30 s, and one that sat idle longer while the Mac slept is not used again. `NetworkDNSTransport.networkChanged()` replaces them all; queries in flight in the pool move to the new connection. A query that fails on a reused connection (server closed it, GOAWAY, REFUSED_STREAM, connection lost) is repeated once on a fresh one inside its original deadline; a brand-new connection that fails is not retried.
- Connections are shared only between equal name, port, URL, bootstrap address and SPKI pin. Each new connection goes through the same verify block / server-trust challenge as before.
- On the bootstrap path a handshake has 5 s, however many queries wait for it, and then starts again on a new connection. A cancelled query lets it finish, and an HTTP/2 connection on which nothing came back for 3 s after a query is replaced, both as for DoT and DoQ. Since a server owes no answer to a cancelled query, a cancellation carries a PING.
- Default transports share one pool per process, so callers that build a transport per query still reuse connections.

## Tests

Covered:

- endpoint/query checks, transaction/question mismatch, truncation, fragmented framing, QUIC FIN requirements, oversize/incomplete/extra message rejection;
- primary success, secondary race, immediate failure/invalid response, losing-operation cancellation, caller cancellation and global timeout;
- real controlled loopback TCP with a split two-byte length prefix, and actual UDP truncation followed by TCP to the same local port;
- DoH URLProtocol fixtures proving POST body/header construction, wire ID zero/restoration, media/status/body-size rejection (URLSession path);
- actual DoT and DoQ framework paths refusing plaintext loopback peers and respecting deadlines;
- the DoT and DoQ pool over scripted connections and a manual clock: sharing, idle close, server close, lost connections, network change, sleep, silence, cancellation and handshake limits;
- real DoT and DoQ servers on loopback (`LocalDNSServer`): authenticated exchanges, handshakes counted over a series of questions, a server that closes or lets the connection run out, and pin mismatches.

Also covered:

- **HPACK against RFC 7541 appendix C** (6): integer examples, the Huffman request examples C.4.1 to C.4.3 (dynamic table across blocks) and response examples C.6.1 to C.6.3 (256-byte table with eviction), literals never/without indexing, table-size-update rules, bad indexes, uppercase names, Huffman padding and EOS rules, round trip of all 256 octets, header-list bound.
- **HTTP/2 and HTTP/1.1 sessions without sockets** (11): request shape (pseudo-headers, END_HEADERS, END_STREAM on DATA, content-length), delivery one byte at a time, SETTINGS/PING acknowledgement, CONTINUATION, padding, 1xx and trailers, status/media-type/size mapping, 16 protocol violations, HTTP/1.1 content-length, chunked with extensions and trailers, close-delimited and 100-continue, and 12 malformed-response cases.
- **A real TLS server on loopback** (12), using the existing synthetic PKI (`Tests/DNSResolverTests/Fixtures`, imported in memory, trusted only through the transport's internal test anchors). The endpoint's host is `resolver.test`, which has no DNS record anywhere, and the socket goes to `127.0.0.1`. The server records the SNI, the negotiated ALPN and the request it receives. Cases: name authenticated at the address over h2 (SNI `resolver.test`, `:authority` `resolver.test:<port>`, POST, path, DNS media type, wire ID zero, app-facing ID restored); Huffman-coded response headers; HTTP/1.1 when the server offers only it, when it ignores ALPN (chunked reply), and when the client restricts itself; 503, redirect, wrong media type and wrong-transaction responses over both protocols; a certificate that does not cover the name (`other.test` at the same address) and an untrusted root are rejected before any request reaches the server; a matching SPKI pin succeeds and a wrong pin sends nothing; a silent server hits the deadline and cancellation returns promptly; nothing listening fails fast; bootstrap-address validation and Codable.
- **Independent interoperability** (1): the same client against Node's `http2` server (`dns-resolver/Tests/DNSResolverTests/Fixtures/interop-doh-server.js`, a child process on loopback, skipped if `node` is absent) over h2 and over HTTP/1.1. Node reported `httpVersion 2.0` / ALPN `h2`, SNI `resolver.test`, authority `resolver.test:<port>`, POST, the DNS media type and the full body. This is the only check that the h2 client agrees with a server we did not write; the in-test server shares our frame and HPACK code.

**Fixture change.** Apple's trust evaluation rejects a TLS server certificate valid for more than 398 days even under a custom anchor (`Certificate exceeds maximum temporal validity period`). The leaf was reissued under the same key for 397 days (SPKI hash unchanged), and tests evaluate it at a fixed date inside that window via an internal `testVerifyDate` that exists only on the test-anchor path. See `Tests/DNSResolverTests/Fixtures/README.md`.

**Not tested:** any exchange with a real Internet resolver, and behaviour under connection reuse there. The bootstrap path has not been exercised against Cloudflare, Google or Quad9; Huffman decoding is covered by the RFC vectors and by Node, but real-world server behaviours (large SETTINGS, GOAWAY after idle, early 103 responses) are covered only by the unit cases above.

## Build and test

```sh
swift test --package-path dns-resolver -Xswiftc -warnings-as-errors
```

Tests need permission for ephemeral loopback sockets. Network tasks and injected transports must cooperate with cancellation; Swift structured concurrency waits for losing child tasks to exit.

## Integration and remaining work

Public APIs are in `Sources/DNSResolver`. `DNSExchangeTransport` is injectable for controlled resolver tests. The package depends only on `../policy-core` and Apple frameworks.

Not done here: scoped cache attribution at the actual boundary, real-resolver tests, resolver metrics and explicit DoH credentials. Domain and profile exceptions live in `filter-platform/` (they are routing policy above this package).

DoT/DoQ connect to a numeric bootstrap IP while authenticating an explicit server name (host = the address, `serverName` = the name). DoH does the same through `bootstrapAddress`. A hostname supplied as a DoT/DoQ connection host, and a DoH endpoint without `bootstrapAddress`, are still resolved by the current system DNS.

## Protocol references

- [RFC 8484, DNS Queries over HTTPS](https://www.rfc-editor.org/rfc/rfc8484): POST body, media type, 65535-byte cap, ID zero.
- [RFC 7858, DNS over TLS](https://www.rfc-editor.org/rfc/rfc7858): TLS and DNS-over-TCP framing.
- [RFC 9250, DNS over Dedicated QUIC Connections](https://www.rfc-editor.org/rfc/rfc9250): `doq`, one bidirectional stream per query, length prefix, ID zero, FIN rules.
