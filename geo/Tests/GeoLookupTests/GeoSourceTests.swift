import Foundation
import Testing

@testable import GeoLookup

struct GeoSourceTests {
    @Test("a valid month names the download file")
    func validMonthNamesTheDownloadFile() {
        #expect(GeoSource.downloadURL(month: "2026-10")?.absoluteString == "https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz")
    }

    @Test(
        "a month that is not a year and a month of 01 to 12 has no download file", arguments: ["2026-13", "2026-00", "202610", "abcd-10", "2026-1", "../../x"])
    func badMonthHasNoDownloadFile(month: String) {
        #expect(GeoSource.downloadURL(month: month) == nil)
    }

    @Test("a download from the DB-IP host over HTTPS is allowed")
    func dbipDownloadIsAllowed() throws {
        #expect(GeoSource.isAllowedDownload(try #require(URL(string: "https://download.db-ip.com/free/x.csv.gz"))))
    }

    @Test(
        "a download from another scheme, host, user or port is refused",
        arguments: [
            "http://download.db-ip.com/x", "https://evil.example/download.db-ip.com", "https://download.db-ip.com.evil.example/x",
            "https://user@download.db-ip.com/x", "https://download.db-ip.com:8443/x", "file:///etc/passwd"
        ])
    func otherDownloadsAreRefused(address: String) throws {
        #expect(!GeoSource.isAllowedDownload(try #require(URL(string: address))))
    }
}
