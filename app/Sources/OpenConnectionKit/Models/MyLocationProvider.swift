import Foundation
import Observation

/// Where this Mac is, for the start of the map's arcs: a place set by hand in the map menu, else the time zone. Nothing
/// is asked of the network or of Location Services, so drawing the map sends nothing off the Mac.
@MainActor @Observable public final class MyLocationProvider {
    public enum Source: String, Sendable { case manual, timeZone }
    public struct Fix: Equatable, Sendable {
        public var latitude: Double, longitude: Double
        public var name: String
        public var source: Source
    }
    public private(set) var fix: Fix
    public var manual: () -> AppSettings.ManualLocation? = { nil }

    public init() {
        let zone = MyLocation.current()
        fix = Fix(latitude: zone.latitude, longitude: zone.longitude, name: zone.city, source: .timeZone)
    }

    /// Works the place out again.
    public func refresh() {
        if let m = manual(), m.isValid {
            fix = Fix(latitude: m.latitude, longitude: m.longitude, name: m.name, source: .manual)
            return
        }
        let zone = MyLocation.current()
        fix = Fix(latitude: zone.latitude, longitude: zone.longitude, name: zone.city, source: .timeZone)
    }
}
