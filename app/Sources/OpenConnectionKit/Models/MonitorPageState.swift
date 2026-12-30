import Foundation

/// How the Map page looks and what is open on it. Kept by `MonitorScreenModel`, so that the page is as it was left after a visit to another one.
public struct MonitorPageState: Codable, Equatable, Sendable {
    public var list = MonitorListState()
    /// Inspector sections closed by title, kept while the inspector switches between row, place and summary.
    public var collapsed: Set<String> = []
    /// What the person chose for the inspector. Without a choice it shows by itself where it leaves room for the map, or when a row is selected.
    public var inspectorChoice: Bool?
    public var showsChart = true
    public var chart = ChartWindow()
}

/// How the map is drawn.
public enum MapLook: String, CaseIterable, Identifiable, Sendable {
    case map, satellite, plot
    public var id: String { rawValue }
}

/// Where the camera was when the map left the screen, once a person had moved it by hand.
public struct MapCameraMemory: Codable, Equatable, Sendable {
    public let x: Double, y: Double, width: Double, height: Double
}
