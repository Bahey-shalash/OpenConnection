import Clocks
import CoreGraphics
import Foundation
import MapKit
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// When Home's picture of the map is drawn, kept and drawn again.
@MainActor struct StillMapKeeperTests {
    /// Stands for the copy of the app: a test answers each request itself.
    @MainActor private final class Copy {
        private(set) var asked: [StillMapRequest] = []
        private var open: [CheckedContinuation<CGImage?, Never>] = []
        func picture(_ request: StillMapRequest) async -> CGImage? {
            asked.append(request)
            return await withCheckedContinuation { open.append($0) }
        }
        func answer(_ image: CGImage?) { open.removeFirst().resume(returning: image) }
        var isDrawing: Bool { !open.isEmpty }
    }
    private let size = CGSize(width: 860, height: 320)
    private let clock = ManualClock()
    private let copy = Copy()
    private let keeper: StillMapKeeper
    private let image: CGImage

    init() throws {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        image = try #require(context?.makeImage())
        keeper = StillMapKeeper(maker: StillMapMaker { [copy] in await copy.picture($0) })
    }
    private func wish(x: Double, width: Double = 2e7, size: CGSize? = nil) -> StillMapKeeper.Wish {
        let (area, size) = (MKMapRect(x: x, y: 7e7, width: width, height: 1e7), size ?? self.size)
        return .init(request: StillMapRequest(rect: StillMapFrame.rect(showing: area, on: size), size: size, showsRelief: false), area: area)
    }
    private func want(_ wish: StillMapKeeper.Wish) { keeper.want(wish, clock: clock) { _ in } }
    private func network(_ isOnline: Bool) { keeper.networkChanged(isOnline: isOnline, clock: clock) { _ in } }
    private func until(_ what: Comment, _ holds: () -> Bool) async {
        for _ in 0..<10_000 where !holds() { await Task.yield() }
        #expect(holds(), what)
    }
    private func drawn(_ wish: StillMapKeeper.Wish) async {
        want(wish)
        await until("asked") { copy.isDrawing }
        copy.answer(image)
        await until("shown") { keeper.still?.request == wish.request }
    }

    @Test("the first drawing is finished although the wish changes, then the last wish counts")
    func firstDrawingIsFinished() async {
        let wishes = [wish(x: 2e7), wish(x: 9e7), wish(x: 1.6e8)]
        want(wishes[0])
        await until("asked") { copy.isDrawing }
        want(wishes[1])
        want(wishes[2])
        copy.answer(image)
        await until("shown") { keeper.still?.request == wishes[0].request }
        await clock.waitForSleepers()
        clock.advance(by: StillMapKeeper.settles)
        await until("asked again") { copy.isDrawing }
        #expect(copy.asked == [wishes[0].request, wishes[2].request])
    }

    @Test("a window that is being resized gets one new picture, when it has its last size")
    func onlyTheLastSizeCounts() async {
        await drawn(wish(x: 9e7))
        for width in [870.0, 880, 890] {
            want(wish(x: 9e7, size: CGSize(width: width, height: 320)))
            await clock.waitForSleepers()
            clock.advance(by: StillMapKeeper.settles / 2)
        }
        await Task.yield()
        #expect(copy.asked.count == 1)
        clock.advance(by: StillMapKeeper.settles / 2)
        await until("asked") { copy.isDrawing }
        #expect(copy.asked.last?.size.width == 890)
    }

    @Test("a later picture that fails is tried again, ever less often")
    func failedPictureIsTriedAgain() async {
        await drawn(wish(x: 2e7))
        let next = wish(x: 1.6e8)
        want(next)
        await clock.waitForSleepers()
        clock.advance(by: StillMapKeeper.settles)
        for wait in [StillMapKeeper.retry, StillMapKeeper.retry * 2] {
            await until("asked") { copy.isDrawing }
            copy.answer(nil)
            await clock.waitForSleepers()
            clock.advance(by: wait - 1)
            #expect(clock.sleeperCount == 1, "not yet")
            clock.advance(by: 1)
        }
        await until("asked") { copy.isDrawing }
        copy.answer(image)
        await until("shown") { keeper.still?.request == next.request }
        #expect(!keeper.needsLiveMap)
    }

    @Test("without any picture the live map takes its place")
    func noPictureAtAll() async {
        want(wish(x: 2e7))
        await until("asked") { copy.isDrawing }
        copy.answer(nil)
        await until("given up") { keeper.needsLiveMap }
    }

    @Test("a picture drawn without a network is drawn again once there is one, and only then")
    func drawnWithoutNetwork() async {
        network(false)
        let place = wish(x: 9e7)
        await drawn(place)
        network(false)
        #expect(clock.sleeperCount == 0 && !copy.isDrawing)
        network(true)
        await clock.waitForSleepers()
        clock.advance(by: StillMapKeeper.settles)
        await until("asked") { copy.isDrawing }
        copy.answer(image)
        await until("done") { !copy.isDrawing }
        for _ in 0..<50 { await Task.yield() }
        network(true)
        for _ in 0..<50 { await Task.yield() }
        #expect(copy.asked.count == 2 && clock.sleeperCount == 0)
    }

    @Test("a page that is gone keeps no picture, and a late one is not taken")
    func stopLetsGo() async {
        await drawn(wish(x: 2e7))
        keeper.stop()
        #expect(keeper.still == nil)
        want(wish(x: 1.6e8))
        await until("asked") { copy.isDrawing }
        keeper.stop()
        copy.answer(image)
        for _ in 0..<50 { await Task.yield() }
        #expect(keeper.still == nil && !keeper.needsLiveMap)
    }
}
