import Clocks
import MapKit
import Network
import SwiftUI

/// Keeps Home's picture of the map up to date, one drawing at a time.
@MainActor @Observable final class StillMapKeeper {
    /// What the page wants to show.
    struct Wish: Equatable {
        var request: StillMapRequest
        /// The part of the world that has to be in view; nil for all of it.
        var area: MKMapRect?

        static func == (a: Wish, b: Wish) -> Bool {
            guard a.request == b.request else { return false }
            guard let one = a.area, let other = b.area else { return a.area == nil && b.area == nil }
            return MKMapRectEqualToRect(one, other)
        }
    }
    private(set) var still: StillMapPicture?
    /// No picture could be made at all.
    private(set) var needsLiveMap = false

    /// How long the area and the size have to stay the same before another picture replaces a good one: a window that is being resized asks
    /// for many sizes, and only the last one counts.
    static let settles: TimeInterval = 0.3
    /// The wait after a later picture failed. It doubles with each failure in a row, up to the longest.
    static let retry: TimeInterval = 5, longestRetry: TimeInterval = 60

    @ObservationIgnored private let maker: StillMapMaker
    @ObservationIgnored private var wish: Wish?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The first drawing goes on when the wish changes: cut short each time, there would be no picture as long as places keep coming.
    @ObservationIgnored private var isDrawing = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var isOnline = true
    /// Without the internet MapKit draws an empty grid and calls it a map.
    @ObservationIgnored private var wasDrawnOffline = false

    init(maker: StillMapMaker = .live) { self.maker = maker }

    /// `shown` is called with each new picture.
    func want(_ new: Wish, clock: any WallClock, shown: @escaping (StillMapRequest) -> Void) {
        guard new != wish || work == nil else { return }
        wish = new
        failures = 0
        if !isDrawing { start(clock, shown) }
    }
    func networkChanged(isOnline: Bool, clock: any WallClock, shown: @escaping (StillMapRequest) -> Void) {
        self.isOnline = isOnline
        if isOnline, wasDrawnOffline, !isDrawing { start(clock, shown) }
    }
    /// The picture is Apple's, and is not kept longer than it is shown.
    func stop() {
        work?.cancel()
        (work, wish, still, isDrawing, wasDrawnOffline) = (nil, nil, nil, false, false)
    }

    private func start(_ clock: any WallClock, _ shown: @escaping (StillMapRequest) -> Void) {
        work?.cancel()
        work = Task { [weak self] in await self?.draw(clock, shown) }
    }
    private func draw(_ clock: any WallClock, _ shown: (StillMapRequest) -> Void) async {
        while let next = wish, !stillDoes(for: next) {
            if still != nil {
                guard (try? await clock.sleep(for: failures == 0 ? Self.settles : wait)) != nil, !Task.isCancelled else { return }
            }
            isDrawing = true
            let isOffline = !isOnline
            let image = await maker.picture(next.request)
            guard !Task.isCancelled else { return }
            isDrawing = false
            if let image {
                failures = 0
                wasDrawnOffline = isOffline || !isOnline
                Motion.run(.quick) { still = StillMapPicture(request: next.request, image: image) }
                shown(next.request)
            } else if still == nil {
                needsLiveMap = true
                return
            } else {
                failures += 1
            }
        }
    }
    private var wait: TimeInterval { min(Self.retry * pow(2, Double(failures - 1)), Self.longestRetry) }
    /// Places come and go with the traffic. As long as they are all in the picture it stays.
    private func stillDoes(for wish: Wish) -> Bool {
        guard let still, still.request.size == wish.request.size, !(isOnline && wasDrawnOffline) else { return false }
        guard still.request != wish.request else { return true }
        return wish.area.map { StillMapFrame.stillDoes(still.request.rect, for: $0, on: wish.request.size) } ?? false
    }

    /// Whether the Mac has a network, now and after each change.
    static func network() -> AsyncStream<Bool> {
        AsyncStream { stream in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { stream.yield($0.status == .satisfied) }
            stream.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .utility))
        }
    }
}
