import Foundation

// SwiftPM synthesises `Bundle.module` for a target that declares resources (traffic-stats/Package.swift gives TrafficStats the
// bundled public suffix list). The generated Xcode build compiles TrafficStats as a static framework with no such
// accessor, so this file supplies it. It resolves to the process's main bundle; generate.py copies the same resource
// files into the app's Contents/Resources and next to the daemon executable (the main bundle of a command-line tool is
// its directory), so `PublicSuffixList.loadBundled()` finds them in either process. The system extension does not carry
// them: a lookup there fails with the list's own `missingResource` error instead of using a default.
extension Bundle {
    static var module: Bundle { .main }
}
