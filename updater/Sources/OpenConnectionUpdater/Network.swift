import Foundation
import CryptoKit

/// Refuses redirects that leave HTTPS or the allowed host set (the vendor does the same domain check).
final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    let hosts: Set<String>
    init(hosts: Set<String>) { self.hosts = hosts }
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, (try? URLPolicy.requireAllowed(url, hosts: hosts)) != nil {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

public struct NetworkLimits: Sendable {
    public var maxFeedBytes = 1_048_576
    public var maxDownloadBytes: Int64 = 512 * 1024 * 1024
    public init() {}
}

struct HTTPSClient {
    let session: URLSession
    let allowedHosts: Set<String>
    let limits: NetworkLimits

    private func request(_ url: URL) throws -> URLRequest {
        try URLPolicy.requireAllowed(url, hosts: allowedHosts)
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        r.setValue("OpenConnectionUpdater/1", forHTTPHeaderField: "User-Agent")
        return r
    }

    func fetchFeed(_ url: URL) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request(url), delegate: RedirectGuard(hosts: allowedHosts))
        try check(response)
        if response.expectedContentLength > Int64(limits.maxFeedBytes) { throw UpdateError.feedTooLarge(Int(response.expectedContentLength)) }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > limits.maxFeedBytes { throw UpdateError.feedTooLarge(data.count) }
        }
        return data
    }

    /// Streams into `destination`, hashing as it goes, aborting as soon as the limit is crossed.
    func download(_ url: URL, to destination: URL, expectedSize: Int64, expectedSHA256: String) async throws {
        let limit = min(expectedSize, limits.maxDownloadBytes)
        let (bytes, response) = try await session.bytes(for: request(url), delegate: RedirectGuard(hosts: allowedHosts))
        try check(response)
        if response.expectedContentLength > limit { throw UpdateError.oversize(limit: limit) }
        FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        var chunk = Data()
        chunk.reserveCapacity(65536)
        func flush() throws {
            if !chunk.isEmpty {
                hasher.update(data: chunk)
                try handle.write(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        for try await b in bytes {
            total += 1
            if total > limit { throw UpdateError.oversize(limit: limit) }
            chunk.append(b)
            if chunk.count >= 65536 { try flush() }
        }
        try flush()
        guard total == expectedSize else { throw UpdateError.sizeMismatch(expected: expectedSize, actual: total) }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard hex == expectedSHA256.lowercased() else { throw UpdateError.hashMismatch }
    }

    private func check(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError.httpStatus(http.statusCode) }
        if let u = response.url { try URLPolicy.requireAllowed(u, hosts: allowedHosts) }
    }
}
