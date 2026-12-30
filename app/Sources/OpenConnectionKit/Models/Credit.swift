import Foundation

/// Work of others that the app ships. Its licence asks for the name, the place it comes from and the licence itself.
struct Credit: Identifiable, Equatable {
    let name: String
    let licence: String
    let source: URL
    let licenceText: URL
    var id: String { name }

    /// The location data behind the map, and the list that says where the name of a site begins ("bbc.co.uk", not "co.uk").
    static let all = [
        Credit(name: GeoAttribution.text, licence: "CC BY 4.0", source: GeoAttribution.url, licenceText: GeoAttribution.licenseURL),
        Credit(
            name: "Public Suffix List, Mozilla Foundation", licence: "MPL 2.0", source: URL(string: "https://publicsuffix.org/list/")!,
            licenceText: URL(string: "https://mozilla.org/MPL/2.0/")!)
    ]
}
