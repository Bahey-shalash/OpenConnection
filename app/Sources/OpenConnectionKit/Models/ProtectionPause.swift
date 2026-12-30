import Foundation

/// How long protection stays off before it turns itself on again. Switched off without an end, it is easily forgotten.
public enum ProtectionPause: CaseIterable, Sendable {
    case quarterHour, hour, morning

    /// Reads on from "Turn Off Protection", and from "Keep it off" for VoiceOver.
    var title: String {
        switch self {
        case .quarterHour: tr("For 15 Minutes")
        case .hour: tr("For 1 Hour")
        case .morning: tr("Until Morning")
        }
    }
    /// Under "Keep it off", where the three stand side by side.
    var shortTitle: String {
        switch self {
        case .quarterHour: tr("15 Min")
        case .hour: tr("1 Hour")
        case .morning: tr("Until Morning")
        }
    }
    /// Always within a day, so the time alone says when.
    func end(from now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .quarterHour: now.addingTimeInterval(900)
        case .hour: now.addingTimeInterval(3600)
        case .morning: calendar.nextDate(after: now, matching: DateComponents(hour: 8, minute: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(43_200)
        }
    }
}
