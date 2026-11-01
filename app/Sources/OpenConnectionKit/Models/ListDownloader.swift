import Foundation
import Observation

/// Downloads a blocklist for a list kept in this app. What the pages need of the subscription fetcher port.
@MainActor @Observable public final class ListDownloader {
    private let fetcher: any SubscriptionFetching

    public init(fetcher: any SubscriptionFetching) { self.fetcher = fetcher }

    /// False while the fetcher is the placeholder: a local (no service) list cannot be downloaded, only imported from a file.
    /// With the service connected it downloads the lists itself.
    public var canDownloadLocally: Bool { !(fetcher is UnavailableSubscriptionFetcher) }
    public func fetch(url: URL) async throws -> Data { try await fetcher.fetch(url: url) }
}
