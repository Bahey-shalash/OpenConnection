import Foundation

/// Where this Mac is, the starting point of the arcs. There is no location permission request: the place is worked out from the
/// time zone (and the region setting as a second guess), so it is a city or a capital, not an address.
struct MyLocation: Equatable {
    var latitude: Double, longitude: Double
    var city: String
    var approximate = true
    var title: String { approximate ? tr("My Location (approximate)") : tr("My Location") }

    /// From the time zone, then the region, then the offset from UTC (the middle of that meridian at 40° north).
    static func current(timeZone: TimeZone = .current, region: String? = Locale.current.region?.identifier) -> MyLocation {
        if let hit = zones[timeZone.identifier] { return MyLocation(latitude: hit.0, longitude: hit.1, city: hit.2) }
        let hours = Double(timeZone.secondsFromGMT()) / 3600
        // The region is a choice of language and formats, which people keep abroad: it counts only near the meridian of the time zone.
        if let region, let hit = regions[region], abs((hit.1 - hours * 15).remainder(dividingBy: 360)) <= 45 {
            return MyLocation(latitude: hit.0, longitude: hit.1, city: hit.2)
        }
        return MyLocation(latitude: 40, longitude: max(-180, min(180, hours * 15)), city: "")
    }

    private static let zones: [String: (Double, Double, String)] = [
        "Europe/Zurich": (47.37, 8.54, "Zurich"), "Europe/Berlin": (52.52, 13.40, "Berlin"), "Europe/Paris": (48.86, 2.35, "Paris"),
        "Europe/London": (51.51, -0.13, "London"),
        "Europe/Madrid": (40.42, -3.70, "Madrid"), "Europe/Rome": (41.90, 12.50, "Rome"), "Europe/Amsterdam": (52.37, 4.90, "Amsterdam"),
        "Europe/Brussels": (50.85, 4.35, "Brussels"),
        "Europe/Vienna": (48.21, 16.37, "Vienna"), "Europe/Stockholm": (59.33, 18.07, "Stockholm"), "Europe/Oslo": (59.91, 10.75, "Oslo"),
        "Europe/Copenhagen": (55.68, 12.57, "Copenhagen"),
        "Europe/Helsinki": (60.17, 24.94, "Helsinki"), "Europe/Warsaw": (52.23, 21.01, "Warsaw"), "Europe/Prague": (50.08, 14.44, "Prague"),
        "Europe/Budapest": (47.50, 19.04, "Budapest"),
        "Europe/Athens": (37.98, 23.73, "Athens"), "Europe/Istanbul": (41.01, 28.98, "Istanbul"), "Europe/Moscow": (55.76, 37.62, "Moscow"),
        "Europe/Kyiv": (50.45, 30.52, "Kyiv"),
        "Europe/Kiev": (50.45, 30.52, "Kyiv"), "Europe/Lisbon": (38.72, -9.14, "Lisbon"), "Europe/Dublin": (53.35, -6.26, "Dublin"),
        "Europe/Bucharest": (44.43, 26.10, "Bucharest"),
        "Europe/Luxembourg": (49.61, 6.13, "Luxembourg"), "Atlantic/Reykjavik": (64.15, -21.94, "Reykjavik"),
        "America/New_York": (40.71, -74.01, "New York"), "America/Chicago": (41.88, -87.63, "Chicago"), "America/Denver": (39.74, -104.99, "Denver"),
        "America/Los_Angeles": (34.05, -118.24, "Los Angeles"),
        "America/Phoenix": (33.45, -112.07, "Phoenix"), "America/Anchorage": (61.22, -149.90, "Anchorage"), "Pacific/Honolulu": (21.31, -157.86, "Honolulu"),
        "America/Toronto": (43.65, -79.38, "Toronto"),
        "America/Vancouver": (49.28, -123.12, "Vancouver"), "America/Halifax": (44.65, -63.57, "Halifax"),
        "America/Mexico_City": (19.43, -99.13, "Mexico City"), "America/Sao_Paulo": (-23.55, -46.63, "São Paulo"),
        "America/Argentina/Buenos_Aires": (-34.60, -58.38, "Buenos Aires"), "America/Bogota": (4.71, -74.07, "Bogotá"),
        "America/Santiago": (-33.45, -70.67, "Santiago"), "America/Lima": (-12.05, -77.04, "Lima"),
        "Asia/Tokyo": (35.68, 139.69, "Tokyo"), "Asia/Seoul": (37.57, 126.98, "Seoul"), "Asia/Shanghai": (31.23, 121.47, "Shanghai"),
        "Asia/Hong_Kong": (22.32, 114.17, "Hong Kong"),
        "Asia/Singapore": (1.35, 103.82, "Singapore"), "Asia/Kolkata": (19.08, 72.88, "Mumbai"), "Asia/Calcutta": (19.08, 72.88, "Mumbai"),
        "Asia/Dubai": (25.20, 55.27, "Dubai"),
        "Asia/Riyadh": (24.71, 46.68, "Riyadh"), "Asia/Tehran": (35.69, 51.39, "Tehran"), "Asia/Bangkok": (13.76, 100.50, "Bangkok"),
        "Asia/Jakarta": (-6.21, 106.85, "Jakarta"),
        "Asia/Manila": (14.60, 120.98, "Manila"), "Asia/Karachi": (24.86, 67.01, "Karachi"), "Asia/Dhaka": (23.81, 90.41, "Dhaka"),
        "Asia/Taipei": (25.03, 121.57, "Taipei"),
        "Asia/Jerusalem": (31.77, 35.22, "Jerusalem"), "Asia/Kuala_Lumpur": (3.14, 101.69, "Kuala Lumpur"),
        "Asia/Ho_Chi_Minh": (10.82, 106.63, "Ho Chi Minh City"),
        "Africa/Cairo": (30.04, 31.24, "Cairo"), "Africa/Johannesburg": (-26.20, 28.05, "Johannesburg"), "Africa/Lagos": (6.52, 3.38, "Lagos"),
        "Africa/Nairobi": (-1.29, 36.82, "Nairobi"),
        "Africa/Casablanca": (33.57, -7.59, "Casablanca"), "Africa/Algiers": (36.75, 3.06, "Algiers"), "Africa/Addis_Ababa": (9.03, 38.74, "Addis Ababa"),
        "Australia/Sydney": (-33.87, 151.21, "Sydney"), "Australia/Melbourne": (-37.81, 144.96, "Melbourne"), "Australia/Perth": (-31.95, 115.86, "Perth"),
        "Australia/Brisbane": (-27.47, 153.03, "Brisbane"),
        "Pacific/Auckland": (-36.85, 174.76, "Auckland")
    ]
    private static let regions: [String: (Double, Double, String)] = [
        "CH": (46.95, 7.45, "Bern"), "DE": (52.52, 13.40, "Berlin"), "FR": (48.86, 2.35, "Paris"), "GB": (51.51, -0.13, "London"), "IT": (41.90, 12.50, "Rome"),
        "ES": (40.42, -3.70, "Madrid"),
        "PT": (38.72, -9.14, "Lisbon"), "NL": (52.37, 4.90, "Amsterdam"), "BE": (50.85, 4.35, "Brussels"), "AT": (48.21, 16.37, "Vienna"),
        "IE": (53.35, -6.26, "Dublin"), "SE": (59.33, 18.07, "Stockholm"),
        "NO": (59.91, 10.75, "Oslo"), "DK": (55.68, 12.57, "Copenhagen"), "FI": (60.17, 24.94, "Helsinki"), "PL": (52.23, 21.01, "Warsaw"),
        "CZ": (50.08, 14.44, "Prague"), "GR": (37.98, 23.73, "Athens"),
        "TR": (39.93, 32.86, "Ankara"), "RU": (55.76, 37.62, "Moscow"), "UA": (50.45, 30.52, "Kyiv"), "US": (38.91, -77.04, "Washington"),
        "CA": (45.42, -75.70, "Ottawa"), "MX": (19.43, -99.13, "Mexico City"),
        "BR": (-15.79, -47.88, "Brasília"), "AR": (-34.60, -58.38, "Buenos Aires"), "CL": (-33.45, -70.67, "Santiago"), "CO": (4.71, -74.07, "Bogotá"),
        "AU": (-35.28, 149.13, "Canberra"),
        "NZ": (-41.29, 174.78, "Wellington"), "JP": (35.68, 139.69, "Tokyo"), "KR": (37.57, 126.98, "Seoul"), "CN": (39.90, 116.41, "Beijing"),
        "IN": (28.61, 77.21, "New Delhi"),
        "SG": (1.35, 103.82, "Singapore"), "AE": (24.45, 54.38, "Abu Dhabi"), "SA": (24.71, 46.68, "Riyadh"), "IL": (31.77, 35.22, "Jerusalem"),
        "EG": (30.04, 31.24, "Cairo"),
        "ZA": (-25.75, 28.19, "Pretoria"), "NG": (9.08, 7.40, "Abuja"), "KE": (-1.29, 36.82, "Nairobi"), "HK": (22.32, 114.17, "Hong Kong"),
        "TW": (25.03, 121.57, "Taipei"),
        "TH": (13.76, 100.50, "Bangkok"), "ID": (-6.21, 106.85, "Jakarta"), "PH": (14.60, 120.98, "Manila"), "MY": (3.14, 101.69, "Kuala Lumpur"),
        "VN": (21.03, 105.85, "Hanoi")
    ]
}
