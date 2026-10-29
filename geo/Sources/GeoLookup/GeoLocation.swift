import Foundation

/// Where an IP address is, as far as the database knows. Original wire/model type.
public struct GeoLocation: Codable, Equatable, Hashable, Sendable {
    /// ISO 3166-1 alpha-2 (upper case), or "ZZ" never: unknown locations are reported as `nil` by the lookup.
    public let countryCode: String
    /// Two-letter continent code as the source gives it: AF, AN, AS, EU, NA, OC, SA.
    public let continentCode: String
    public let region: String?
    public let city: String?
    /// Degrees, nil when the source has no coordinates for the range.
    public let latitude: Double?
    public let longitude: Double?
    public init(countryCode: String, continentCode: String, region: String? = nil, city: String? = nil, latitude: Double? = nil, longitude: Double? = nil) {
        self.countryCode = countryCode
        self.continentCode = continentCode
        self.region = region
        self.city = city
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Provenance and licence of a built database. Stored inside the file and in the state file next to it.
public struct GeoMetadata: Codable, Equatable, Sendable {
    public var databaseName: String
    public var sourceURL: String
    public var sourceFileName: String
    /// SHA-256 (hex) of the downloaded archive the database was built from.
    public var sourceSHA256: String
    /// "YYYY-MM": the month the source dataset is for.
    public var datasetMonth: String
    public var licence: String
    public var licenceURL: String
    /// Text the licence requires wherever the data is used.
    public var attribution: String
    public var attributionURL: String
    /// When the file was built; the epoch when the caller left it unstamped. The updater stamps its clock's time.
    public var builtAt: Date
    public var ipv4Ranges: Int
    public var ipv6Ranges: Int
    public var places: Int
    public init(
        databaseName: String = GeoSource.databaseName, sourceURL: String, sourceFileName: String, sourceSHA256: String, datasetMonth: String,
        licence: String = GeoSource.licence, licenceURL: String = GeoSource.licenceURL, attribution: String = GeoSource.attribution,
        attributionURL: String = GeoSource.attributionURL,
        builtAt: Date = Date(timeIntervalSince1970: 0), ipv4Ranges: Int = 0, ipv6Ranges: Int = 0, places: Int = 0
    ) {
        self.databaseName = databaseName
        self.sourceURL = sourceURL
        self.sourceFileName = sourceFileName
        self.sourceSHA256 = sourceSHA256
        self.datasetMonth = datasetMonth
        self.licence = licence
        self.licenceURL = licenceURL
        self.attribution = attribution
        self.attributionURL = attributionURL
        self.builtAt = builtAt
        self.ipv4Ranges = ipv4Ranges
        self.ipv6Ranges = ipv6Ranges
        self.places = places
    }
}

/// The one data source this package knows. DB-IP publishes monthly files; the licence requires attribution.
public enum GeoSource {
    public static let databaseName = "DB-IP IP to City Lite"
    public static let licence = "Creative Commons Attribution 4.0 International (CC BY 4.0)"
    public static let licenceURL = "https://creativecommons.org/licenses/by/4.0/"
    public static let attributionURL = "https://db-ip.com"
    /// DB-IP's own wording for the IP to City Lite database. It must stay visible wherever the data is shown.
    public static let attribution = "IP Geolocation by DB-IP"
    public static let allowedDownloadHost = "download.db-ip.com"
    /// Monthly file for a "YYYY-MM" dataset month.
    public static func downloadURL(month: String) -> URL? {
        guard month.count == 7, month.dropFirst(4).first == "-", Int(month.prefix(4)) != nil, let m = Int(month.suffix(2)), (1...12).contains(m) else {
            return nil
        }
        return URL(string: "https://\(allowedDownloadHost)/free/dbip-city-lite-\(month).csv.gz")
    }
    public static func fileName(month: String) -> String { "dbip-city-lite-\(month).csv.gz" }
    /// True only for https URLs on the DB-IP download host.
    public static func isAllowedDownload(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == allowedDownloadHost && url.user == nil && url.port == nil
    }
}
