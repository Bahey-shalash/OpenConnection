import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MapKit
import Synchronization

/// A picture of Apple's map for Home, made by a second, short-lived copy of the app (`StillMapDrawer`).
///
/// A live map costs the app over 100 MB, which MapKit does not give back when the map goes. A picture of it takes 4. Making one takes MapKit
/// some hundred megabytes for a second, and those end with the copy that made it.
///
/// Apple's terms let map pictures be kept only as long as they are in use: the picture comes through a pipe, is never written to disk and
/// goes with the page that shows it.
struct StillMapRequest: Codable, Equatable, Sendable {
    /// The part of the world, in the shape of `size`.
    var x: Double, y: Double, width: Double, height: Double
    /// In points.
    var size: CGSize
    var showsRelief: Bool

    init(rect: MKMapRect, size: CGSize, showsRelief: Bool) {
        (x, y, width, height) = (rect.minX, rect.minY, rect.width, rect.height)
        self.size = size
        self.showsRelief = showsRelief
    }
    var rect: MKMapRect { MKMapRect(x: x, y: y, width: width, height: height) }

    // MARK: on the way to the copy

    /// Asks a copy of the app to draw. What to draw comes through its standard input: every user of the Mac can read the arguments of a
    /// program, and an edge of the area can be the place of this Mac.
    static let argument = "--draw-map"
    /// A request is far shorter.
    static let longestMessage = 4_096
    var message: Data? { try? JSONEncoder().encode(self) }
    /// Any program can start a copy, so sizes that make no sense are refused.
    init?(message: Data) {
        guard let new = try? JSONDecoder().decode(Self.self, from: message), new.width > 0, new.height > 0 else { return nil }
        guard (1...4_000).contains(new.size.width), (1...4_000).contains(new.size.height) else { return nil }
        self = new
    }
}

/// Which part of the world a still map shows.
enum StillMapFrame {
    /// MapKit never draws the world narrower than this many points, so a narrow map cannot show all of it.
    static let narrowestWorld: Double = 1_500
    /// Asked for more than half of the world from west to east, MapKit draws a picture of half of it and does not say so. The pins then stood
    /// beside their places.
    static let widest: Double = MKMapRect.world.width / 2
    /// Whether Apple prints the names of cities on a picture. It does where the whole world would be at least 2,048 points wide.
    static func printsCities(_ rect: MKMapRect, on size: CGSize) -> Bool { Double(size.width) * MKMapRect.world.width / rect.width >= 2_000 }
    /// `size`, or a smaller one of the same shape on which MapKit's narrowest world shows no more than a picture can.
    static func room(on size: CGSize) -> CGSize {
        let scale = min(1, narrowestWorld / 2 / max(1, Double(size.width)))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// `rect` whole, in the shape of `size`, and no more of the world than MapKit would show there.
    static func rect(showing rect: MKMapRect, on size: CGSize) -> MKMapRect {
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return rect }
        let shape = Double(size.width / size.height)
        let world = MKMapRect.world
        let widest = min(Double(size.width) * world.width / narrowestWorld, world.height * shape, Self.widest)
        let width = min(max(rect.width, rect.height * shape), widest)
        let height = width / shape
        // North and south of the world there is nothing. To the east and west it goes on.
        let y = min(max(rect.midY - height / 2, world.minY), world.maxY - height)
        return MKMapRect(x: rect.midX - width / 2, y: y, width: width, height: height)
    }

    /// Whether the picture that shows `shown` still does for `wanted`: places come and go with the traffic, and a new picture for each would be
    /// wasted work and a restless page. It does while all of it is in view and not lost in a much larger part of the world than a new picture
    /// of `size` would show.
    static func stillDoes(_ shown: MKMapRect, for wanted: MKMapRect, on size: CGSize) -> Bool {
        shown.insetBy(dx: -shown.width * 0.02, dy: -shown.height * 0.02).contains(wanted) && shown.width <= rect(showing: wanted, on: size).width * 1.8
    }
}

/// Draws a still map and ends. It runs in a copy of the app that was started for nothing else.
public enum StillMapDrawer {
    /// How long the copy may take. It must not stay behind when something hangs.
    private static let patience: UInt32 = 10

    /// Draws and never returns when the arguments ask for a map; does nothing otherwise.
    public static func drawIfAsked(_ arguments: [String] = CommandLine.arguments) {
        guard arguments.contains(StillMapRequest.argument) else { return }
        alarm(patience)
        guard let message = try? FileHandle.standardInput.read(upToCount: StillMapRequest.longestMessage), let request = StillMapRequest(message: message)
        else { exit(64) }
        let options = MKMapSnapshotter.Options()
        options.mapRect = request.rect
        options.size = request.size
        options.appearance = NSAppearance(named: .darkAqua)
        let map = MKStandardMapConfiguration(elevationStyle: request.showsRelief ? .realistic : .flat, emphasisStyle: .default)
        map.pointOfInterestFilter = .includingAll
        options.preferredConfiguration = map
        let snapshotter = MKMapSnapshotter(options: options)
        snapshotter.start(with: .global()) { snapshot, _ in
            guard let picture = snapshot?.image.cgImage(forProposedRect: nil, context: nil, hints: nil), let data = png(slim(picture)) else { exit(1) }
            do { try FileHandle.standardOutput.write(contentsOf: data) } catch { exit(1) }
            exit(0)
        }
        withExtendedLifetime(snapshotter) { dispatchMain() }
    }
    /// MapKit draws 16 bits for each colour. The app would hold twice the memory for a difference nobody sees.
    static func slim(_ picture: CGImage) -> CGImage {
        guard picture.bitsPerComponent > 8, let space = picture.colorSpace,
            let context = CGContext(
                data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return picture }
        context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        return context.makeImage() ?? picture
    }
    static func png(_ picture: CGImage) -> Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, picture, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}

/// Has a still map made. nil when it could not be: the live map takes its place then.
struct StillMapMaker: Sendable {
    var picture: @Sendable (StillMapRequest) async -> CGImage?

    static let live = StillMapMaker { request in
        guard let program = Bundle.main.executableURL, let message = request.message else { return nil }
        guard let data = await output(of: program, arguments: [StillMapRequest.argument], input: message) else { return nil }
        return image(from: data)
    }

    /// What the program writes until it ends, or nil when it fails. It ends early when nobody waits for it any more. `input` is short enough
    /// for the pipe to hold, so it is all there before the program starts.
    static func output(of program: URL, arguments: [String], input: Data = Data()) async -> Data? {
        let process = Process()
        let (pipe, words) = (Pipe(), Pipe())
        do {
            try words.fileHandleForWriting.write(contentsOf: input)
            try words.fileHandleForWriting.close()
        } catch { return nil }
        process.executableURL = program
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = words
        let running = Running(process)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    guard running.start() else { return done.resume(returning: nil) }
                    let data = try? pipe.fileHandleForReading.readToEnd()
                    process.waitUntilExit()
                    let isGood = process.terminationReason == .exit && process.terminationStatus == 0
                    done.resume(returning: isGood ? data : nil)
                }
            }
        } onCancel: {
            running.stop()
        }
    }
    static func image(from data: Data) -> CGImage? {
        // Decoded here and not on the main thread when it is first shown.
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, options) }
    }

    /// The process, which is stopped from another thread than the one that started it.
    private final class Running: Sendable {
        private struct State: @unchecked Sendable {
            let process: Process
            var isStopped = false
        }
        private let state: Mutex<State>
        init(_ process: Process) { state = Mutex(State(process: process)) }
        func start() -> Bool { state.withLock { !$0.isStopped && (try? $0.process.run()) != nil } }
        func stop() {
            state.withLock { state in
                state.isStopped = true
                if state.process.isRunning { state.process.terminate() }
            }
        }
    }
}
