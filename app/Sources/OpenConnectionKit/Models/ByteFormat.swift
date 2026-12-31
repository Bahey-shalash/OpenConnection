import Foundation

public enum ByteFormat {
    /// "0 B" rather than "Zero KB", otherwise the system's file-size style.
    public static func file(_ count: UInt64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: Int64(clamping: count))
    }
    public static func string(_ bytes: UInt64, bits: Bool = false, locale: Locale = .current) -> String {
        let value = bits ? Double(bytes) * 8 : Double(bytes)
        let units = bits ? ["b", "kb", "Mb", "Gb", "Tb"] : ["B", "KB", "MB", "GB", "TB"]
        var v = value
        var i = 0
        // 999.95 is written as 1000.0, which belongs to the next unit.
        while v >= 999.95, i < units.count - 1 {
            v /= 1000
            i += 1
        }
        return i == 0 ? "\(Int(v)) \(units[0])" : String(format: "%.1f %@", locale: locale, v, units[i])
    }
}
