import CoreGraphics

/// The smallest widths of the main window and of the columns inside it. A window narrower than its columns does not shrink them: it slides
/// the content under its left edge, which cut the sidebar's labels ("tivity"). So the window's minimum is made of the columns' minimums.
enum WindowLayout {
    static let sidebar: ClosedRange<CGFloat> = 200...260
    static let monitorList: CGFloat = 280
    static let monitorMap: CGFloat = 560
    static let monitorLog: CGFloat = 300
    static let monitorInspector: CGFloat = 260
    /// Two column dividers, and room for the scroll bars.
    private static let dividers: CGFloat = 20

    /// The Activity page with the map (its inspector floats over the map) or with the log and the inspector beside it.
    static let monitor = monitorList + max(monitorMap, monitorLog + monitorInspector) + dividers
    static let main = sidebar.upperBound + monitor
}
