import Clocks
import CryptoKit
import FileSystemPort
import Foundation
import GroupMembershipPort
import HTTPTransport

/// A contract the adapter and its fake must both meet. Each suite throws the first broken clause; a test calls it once with
/// the live adapter and once with the fake, so the fake cannot drift from what the real thing does.
public struct ContractFailure: Error, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}

private func require(_ condition: Bool, _ clause: @autoclosure () -> String) throws {
    if !condition { throw ContractFailure(clause()) }
}

private struct BodyFailure: Error { init() {} }

public enum FileSystemContract {
    /// Runs every clause inside `root`, an empty directory that already exists.
    public static func verify(_ fs: some FileSystem, root: URL) throws {
        let file = root.appendingPathComponent("a.bin")
        do {
            _ = try fs.read(file)
            throw ContractFailure("reading a missing file must throw notFound")
        } catch FileSystemError.notFound {}
        try require(try fs.readIfPresent(file) == nil, "readIfPresent of a missing file is nil")
        try require(!fs.exists(file), "a missing file does not exist")

        try fs.replace(file, with: Data([1, 2, 3]), mode: 0o600, durable: true)
        try require(try fs.read(file) == Data([1, 2, 3]), "replace then read returns the bytes")
        let attributes = try fs.attributes(file)
        try require(attributes.kind == .regular && attributes.size == 3 && attributes.mode == 0o600, "replace sets kind, size and the given mode")
        try fs.replace(file, with: Data([9]), mode: 0o644, durable: false)
        try require(try fs.read(file) == Data([9]) && (try fs.attributes(file)).mode == 0o644, "a second replace swaps bytes and mode")

        let streamed = root.appendingPathComponent("streamed.bin")
        try fs.replace(streamed, mode: 0o600, durable: true) { sink in
            try sink.write(Data([1, 2]))
            try sink.write(Data([3]))
        }
        try require(try fs.read(streamed) == Data([1, 2, 3]), "a streamed replace writes the pieces in order")
        do {
            try fs.replace(streamed, mode: 0o600, durable: true) { sink in
                try sink.write(Data([7, 7, 7, 7]))
                throw BodyFailure()
            }
            throw ContractFailure("a streamed replace whose body throws must throw")
        } catch is BodyFailure {}
        try require(
            try fs.read(streamed) == Data([1, 2, 3]) && !(try fs.list(root).contains { $0.lastPathComponent.hasSuffix(".tmp") }),
            "a failed streamed replace leaves the target untouched and no temporary file")
        try fs.remove(streamed)

        let nested = root.appendingPathComponent("x/y/z")
        try fs.createDirectory(nested, mode: 0o700)
        try fs.createDirectory(nested, mode: 0o700)
        try require(
            (try fs.attributes(nested)).kind == .directory && (try fs.attributes(nested)).mode == 0o700, "createDirectory makes parents and is idempotent")
        try require(try fs.list(root).map(\.lastPathComponent) == ["a.bin", "x"], "list is sorted and holds only entries")

        let moved = root.appendingPathComponent("b.bin")
        try fs.move(file, to: moved)
        try require(!fs.exists(file) && (try fs.read(moved)) == Data([9]), "move renames")

        try fs.replace(file, with: Data([1]), mode: 0o600, durable: false)
        let aside = try fs.moveAside(file, suffix: "corrupt")
        try require(aside?.lastPathComponent == "a.bin.corrupt" && !fs.exists(file), "moveAside renames beside the file")
        try fs.replace(file, with: Data([2]), mode: 0o600, durable: false)
        try require(try fs.moveAside(file, suffix: "corrupt")?.lastPathComponent == "a.bin.corrupt-2", "moveAside never overwrites")
        try require(try fs.moveAside(file, suffix: "corrupt") == nil, "moveAside of a missing file is nil")

        let tree = root.appendingPathComponent("tree")
        try fs.createDirectory(tree.appendingPathComponent("inner"), mode: 0o755)
        try fs.replace(tree.appendingPathComponent("inner/f.bin"), with: Data([7, 7]), mode: 0o640, durable: false)
        let clone = root.appendingPathComponent("clone")
        try fs.copy(tree, to: clone)
        let copied = clone.appendingPathComponent("inner/f.bin")
        try require(
            (try fs.read(copied)) == Data([7, 7]) && (try fs.attributes(copied)).mode == 0o640 && fs.exists(tree),
            "copy duplicates a tree with its modes and leaves the source")
        do {
            try fs.copy(tree, to: clone)
            throw ContractFailure("copy onto an existing path must throw")
        } catch FileSystemError.io {}
        do {
            try fs.copy(root.appendingPathComponent("never-existed"), to: root.appendingPathComponent("nowhere"))
            throw ContractFailure("copy of a missing path must throw notFound")
        } catch FileSystemError.notFound {}
        try fs.remove(tree)
        try fs.remove(clone)

        try fs.setMode(moved, mode: 0o640)
        try require((try fs.attributes(moved)).mode == 0o640, "setMode changes the permission bits")

        do {
            try fs.swap(moved, aside!)
            try require((try fs.read(moved)) == Data([1]) && (try fs.read(aside!)) == Data([9]), "swap exchanges contents")
        } catch FileSystemError.unsupported {}

        try fs.remove(root.appendingPathComponent("x"))
        try fs.remove(root.appendingPathComponent("never-existed"))
        try require(!fs.exists(nested) && !fs.exists(root.appendingPathComponent("x")), "remove deletes a tree and ignores missing paths")
    }
}

public enum ClockContract {
    /// `advance` moves the clock under test forward by at least `seconds` (a live clock waits; a manual clock is advanced).
    public static func verify(_ clock: some WallClock, advance: @Sendable (TimeInterval) async -> Void) async throws {
        let start = clock.now()
        let startUptime = clock.uptime()
        let deadline = start.addingTimeInterval(0.05)
        async let slept: Void = clock.sleep(until: deadline)
        await advance(0.05)
        try await slept
        try require(clock.now() >= deadline, "sleep(until:) returns only once now() has reached the deadline")
        try require(clock.uptime() >= startUptime, "uptime never goes backwards")
        let uptimeBefore = clock.uptime()
        async let waited: Void = clock.sleep(for: 0.05)
        await advance(0.05)
        try await waited
        try require(clock.uptime() - uptimeBefore >= 0.05, "sleep(for:) returns only once that much uptime has passed")
        let elapsedBefore = clock.elapsed()
        async let measured: Void = clock.sleep(untilElapsed: elapsedBefore + 0.05, tolerance: 0)
        await advance(0.05)
        try await measured
        try require(clock.elapsed() - elapsedBefore >= 0.05, "sleep(untilElapsed:) returns only once elapsed() has reached the deadline")
        let past = clock.now().addingTimeInterval(-10)
        try await clock.sleep(until: past)

        let task = Task { try await clock.sleep(until: clock.now().addingTimeInterval(3600)) }
        task.cancel()
        do {
            try await task.value
            throw ContractFailure("a cancelled sleep must throw")
        } catch is CancellationError {}
    }
}

public enum HTTPTransportContract {
    /// `transport` must answer `base` + "/ok" with 200 and body "hello" and header `X-Test: 1`, "/big" with 200 and 1,000 bytes,
    /// "/hop" with a redirect to "/ok", "/away" with a redirect to `outside` (an HTTPS URL on another host), and "/notfound" with 404.
    public static func verify(_ transport: some HTTPTransport, base: URL, outside: URL, scratch: URL) async throws {
        let host = base.host!.lowercased()
        let limits = TransportLimits(maximumBodyBytes: 10_000) { $0.host?.lowercased() == host }
        let ok = try await transport.get(HTTPRequest(url: base.appendingPathComponent("ok")), limits: limits)
        try require(ok.status == 200 && ok.body == Data("hello".utf8) && ok.headers["x-test"] == "1", "a plain GET returns status, body and lower-case headers")

        let hop = try await transport.get(HTTPRequest(url: base.appendingPathComponent("hop")), limits: limits)
        try require(hop.status == 200 && hop.finalURL.lastPathComponent == "ok", "an allowed redirect is followed and finalURL names the target")

        let missing = try await transport.get(HTTPRequest(url: base.appendingPathComponent("notfound")), limits: limits)
        try require(missing.status == 404, "a non-2xx status is returned, not thrown")

        do {
            _ = try await transport.get(HTTPRequest(url: base.appendingPathComponent("away")), limits: limits)
            throw ContractFailure("a redirect to a refused host must throw refusedRedirect")
        } catch HTTPTransportError.refusedRedirect {}

        do {
            _ = try await transport.get(
                HTTPRequest(url: base.appendingPathComponent("hop")), limits: TransportLimits(maximumRedirects: 0, maximumBodyBytes: 10_000))
            throw ContractFailure("more redirects than allowed must throw tooManyRedirects")
        } catch HTTPTransportError.tooManyRedirects {}

        do {
            _ = try await transport.get(HTTPRequest(url: base.appendingPathComponent("big")), limits: TransportLimits(maximumBodyBytes: 999))
            throw ContractFailure("a body over the cap must throw bodyTooLarge")
        } catch HTTPTransportError.bodyTooLarge(let limit) {
            try require(limit == 999, "bodyTooLarge names the cap")
        }

        var plain = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        plain.scheme = "http"
        do {
            _ = try await transport.get(HTTPRequest(url: plain.url!.appendingPathComponent("ok")), limits: TransportLimits(maximumBodyBytes: 10_000))
            throw ContractFailure("an http URL must throw refusedURL")
        } catch HTTPTransportError.refusedURL {}

        let file = scratch.appendingPathComponent("download.bin")
        let download = try await transport.download(HTTPRequest(url: base.appendingPathComponent("big")), to: file, limits: limits)
        let written = try Data(contentsOf: file)
        let digest = SHA256.hash(data: written).map { String(format: "%02x", $0) }.joined()
        try require(
            download.byteCount == 1_000 && written.count == 1_000 && download.sha256 == digest,
            "download streams the body to the file with its size and SHA-256")
    }
}

public enum GroupMembershipContract {
    /// The accounts every macOS has: root (0) is in `admin`, `nobody` (4294967294) is not, and an unknown group answers nil.
    /// Seed a fake with `FixedGroupMembership.admins([0])` to meet it.
    public static func verify(_ membership: some GroupMembership) throws {
        try require(membership.isMember(userID: 0, ofGroup: "admin") == true, "root is a member of admin")
        try require(membership.isMember(userID: 4_294_967_294, ofGroup: "admin") == false, "nobody is not a member of admin")
        try require(membership.isMember(userID: 0, ofGroup: "openconnection-no-such-group") == nil, "an unknown group answers nil")
    }
}
