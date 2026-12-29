import Darwin
import Foundation

/// Lifetime token source for `untilRestart` rules: the kernel's identifier of this boot. It changes at every restart and only then. (The
/// kernel's boot time is no substitute: it moves when the clock is corrected, which would end every such rule early.)
public enum BootIdentity {
    public static func current() -> String {
        var text = [CChar](repeating: 0, count: 64)
        var size = text.count
        guard sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0, text[0] != 0 else { return "boot:unknown" }
        return "boot:" + String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
