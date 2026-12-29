import Clocks
import FileSystemPort
import Foundation

/// Tells once when the running program's file has been replaced, as an update of the app does. macOS goes on running the old program until
/// the process ends, so without this an updated service would start working only after a restart of the Mac.
public final class ExecutableWatch: Sendable {
    /// How often the file is looked at. One look reads its attributes, nothing else.
    static let interval: TimeInterval = 30

    private let executable: URL
    private let fileSystem: any FileSystem
    private let clock: any WallClock
    private let loop: ScheduledLoop

    public init(executable: URL, fileSystem: any FileSystem, clock: any WallClock) {
        self.executable = executable
        self.fileSystem = fileSystem
        self.clock = clock
        loop = ScheduledLoop(clock: clock)
    }

    /// Starts watching; `onReplaced` is called at most once. A missing file is not a replacement: the service goes on protecting. A new file
    /// counts when two looks in a row find the same one, so a copy in progress is not started.
    public func start(onReplaced: @escaping @Sendable () -> Void) {
        guard let original = try? fileSystem.attributes(executable) else { return }
        loop.start { [loop, clock, fileSystem, executable] in
            var candidate: FileAttributes?
            while !Task.isCancelled {
                await loop.sleep(until: clock.now().addingTimeInterval(Self.interval))
                guard !Task.isCancelled else { return }
                let found = try? fileSystem.attributes(executable)
                if let found, found != original, found == candidate {
                    onReplaced()
                    return
                }
                candidate = found == original ? nil : found
            }
        }
    }

    public func stop() async { await loop.stop() }
}
