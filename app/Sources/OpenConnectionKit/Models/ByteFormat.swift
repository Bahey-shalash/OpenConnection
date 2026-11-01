import Foundation

public enum ByteFormat {
    public static func string(_ bytes: UInt64, bits: Bool = false) -> String {
        let value = bits ? Double(bytes) * 8 : Double(bytes)
        let units = bits ? ["b", "kb", "Mb", "Gb", "Tb"] : ["B", "KB", "MB", "GB", "TB"]
        var v = value
        var i = 0
        while v >= 1000, i < units.count - 1 {
            v /= 1000
            i += 1
        }
        return i == 0 ? "\(Int(v)) \(units[0])" : String(format: "%.1f %@", v, units[i])
    }
}
