import Foundation

/// A folder under the system temporary directory that is removed when the object is released.
///
/// A suite that needs files declares one as a stored property. Swift Testing makes a new suite value for every test and
/// releases it when the test ends, so the folder lives exactly as long as the test and no `tearDown` is needed:
///
///     struct StoreTests {
///         private let scratch = ScratchFolder("store")
///         @Test("a saved file is read back") func savedFileIsReadBack() throws {
///             let directory = try scratch.directory()
///             ...
///         }
///     }
public final class ScratchFolder: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var made = 0

    public init(_ prefix: String = "tests") {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// A new, empty directory inside the folder. Every call returns a different one.
    public func directory() throws -> URL {
        let number = lock.withLock { () -> Int in
            made += 1
            return made
        }
        let directory = url.appendingPathComponent("\(number)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
