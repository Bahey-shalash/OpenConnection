import Darwin
import Foundation

/// Lifetime token source for `untilRestart` rules: the kernel boot time. Changes at every restart.
public enum BootIdentity {
    public static func current() -> String {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        var name: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&name, 2, &value, &size, nil, 0) == 0 else { return "boot:unknown" }
        return "boot:\(value.tv_sec).\(value.tv_usec)"
    }
}
