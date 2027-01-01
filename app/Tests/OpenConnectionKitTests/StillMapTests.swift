import CoreGraphics
import Foundation
import MapKit
import Testing
@testable import OpenConnectionKit

/// The picture of the map on Home: what it shows, when a new one is made, and how the copy of the app that draws it is asked.
struct StillMapTests {
    private let size = CGSize(width: 860, height: 320)

    @Test("a request survives the way to the copy, and nonsense is refused")
    func messageRoundTrip() throws {
        let request = StillMapRequest(rect: MKMapRect(x: 9.1e7, y: 6.2e7, width: 8.6e7, height: 3.2e7), size: size, showsRelief: true)
        let message = try #require(request.message)
        #expect(message.count < StillMapRequest.longestMessage)
        #expect(StillMapRequest(message: message) == request)
        #expect(StillMapRequest(message: Data()) == nil)
        #expect(StillMapRequest(message: Data("--draw-map".utf8)) == nil)
        var other = request
        other.width = .nan
        #expect(other.message == nil)
        (other.width, other.size.width) = (1, 90_000)
        #expect(try StillMapRequest(message: #require(other.message)) == nil)
    }

    @Test("the copy gets its request through its input, where nobody else can read it")
    func requestGoesThroughTheInput() async {
        let cat = URL(fileURLWithPath: "/bin/cat")
        #expect(await StillMapMaker.output(of: cat, arguments: [], input: Data("a place".utf8)) == Data("a place".utf8))
        #expect(await StillMapMaker.output(of: cat, arguments: []) ?? Data() == Data(), "no input ends at once")
    }

    @Test("the frame shows the whole area in the shape of the card and stays inside the world")
    func frameShowsTheArea() {
        let area = MKMapRect(x: 1.2e8, y: 7e7, width: 2e7, height: 2e7)
        let shown = StillMapFrame.rect(showing: area, on: size)
        #expect(shown.contains(area))
        #expect(abs(shown.width / shown.height - 860.0 / 320.0) < 1e-6)
        let north = StillMapFrame.rect(showing: MKMapRect(x: 1.2e8, y: 0, width: 4e7, height: 1e6), on: size)
        #expect(north.minY >= 0)
        let world = StillMapFrame.rect(showing: .world, on: size)
        #expect(world.minY >= 0 && world.maxY <= MKMapRect.world.maxY && world.width <= MKMapRect.world.width)
    }

    @Test("no picture shows more than half of the world from west to east, which is all MapKit draws", arguments: [600.0, 912, 992, 1_400])
    func halfTheWorldAtMost(width: Double) {
        let card = CGSize(width: width, height: 297)
        let shown = StillMapFrame.rect(showing: .world, on: card)
        #expect(shown.width <= MKMapRect.world.width / 2)
        #expect(abs(shown.width / shown.height - width / 297) < 1e-6)
        // Places picked for this room are all on the picture.
        let room = StillMapFrame.room(on: card)
        #expect(room.width / StillMapFrame.narrowestWorld <= 0.5 && room.width <= card.width)
        #expect(abs(room.width / room.height - width / 297) < 1e-6)
    }

    @Test("Apple prints the names of cities on a picture of Europe, and none on one of half the world on Home's card")
    func printedCities() {
        let world = MKMapRect.world
        let europe = MKMapRect(x: world.midX, y: world.midY, width: world.width / 3, height: world.width / 10)
        let half = MKMapRect(x: 0, y: 0, width: world.width / 2, height: world.width / 7)
        #expect(StillMapFrame.printsCities(europe, on: CGSize(width: 992, height: 297)))
        #expect(!StillMapFrame.printsCities(half, on: CGSize(width: 992, height: 297)))
    }

    @Test("a picture stays while its places are in view, and goes when one is outside or the area is much smaller")
    func whenAPictureStillDoes() {
        let shown = MKMapRect(x: 1e8, y: 6e7, width: 8e7, height: 3e7)
        #expect(StillMapFrame.stillDoes(shown, for: MKMapRect(x: 1.1e8, y: 6.2e7, width: 6e7, height: 2e7), on: size))
        #expect(!StillMapFrame.stillDoes(shown, for: MKMapRect(x: 0.8e8, y: 6.2e7, width: 6e7, height: 2e7), on: size))
        #expect(!StillMapFrame.stillDoes(shown, for: MKMapRect(x: 1.1e8, y: 6.2e7, width: 2e7, height: 1e7), on: size))
        // A narrow area in a wide card: the picture is as wide as the card asks for, which is no reason for another one.
        let (narrow, wide) = (MKMapRect(x: 1.2e8, y: 6e7, width: 2e7, height: 2e7), CGSize(width: 1_400, height: 320))
        #expect(StillMapFrame.stillDoes(StillMapFrame.rect(showing: narrow, on: wide), for: narrow, on: wide))
    }

    @Test("a line over the seam of the world is drawn in two pieces")
    func linesBreakAtTheSeam() {
        let points = [CGPoint(x: 900, y: 10), CGPoint(x: 990, y: 12), CGPoint(x: 5, y: 14), CGPoint(x: 60, y: 16)]
        #expect(StillLines.pieces(points, world: 1_000) == [Array(points[0..<2]), Array(points[2...])])
        #expect(StillLines.pieces(points, world: 5_000) == [points])
    }

    @Test("the picture comes through a pipe; a program that fails or is missing gives none")
    func outputOfAProgram() async throws {
        let shell = URL(fileURLWithPath: "/bin/sh")
        #expect(await StillMapMaker.output(of: shell, arguments: ["-c", "printf picture"]) == Data("picture".utf8))
        #expect(await StillMapMaker.output(of: shell, arguments: ["-c", "printf half; exit 1"]) == nil)
        #expect(await StillMapMaker.output(of: URL(fileURLWithPath: "/nowhere/program"), arguments: []) == nil)
    }

    @Test("a picture nobody waits for any more is not finished", .timeLimit(.minutes(1)))
    func cancellingStopsTheProgram() async {
        let drawing = Task { await StillMapMaker.output(of: URL(fileURLWithPath: "/bin/sleep"), arguments: ["600"]) }
        drawing.cancel()
        #expect(await drawing.value == nil)
    }

    @Test("a picture is the same after the pipe")
    func pictureRoundTrip() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let picture = try #require(context.makeImage())
        let read = try #require(StillMapDrawer.png(picture).flatMap(StillMapMaker.image))
        #expect(read.width == 12 && read.height == 8)
    }

    @Test("a picture of 16 bits for each colour becomes one of 8 of the same size and colours")
    func slimPicture() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let context = try #require(CGContext(data: nil, width: 6, height: 4, bitsPerComponent: 16, bytesPerRow: 0, space: space, bitmapInfo: info))
        context.setFillColor(try #require(CGColor(colorSpace: space, components: [0.2, 0.4, 0.8, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
        let slim = StillMapDrawer.slim(try #require(context.makeImage()))
        #expect(slim.bitsPerComponent == 8 && slim.width == 6 && slim.height == 4 && slim.colorSpace == space)
        let bytes = try #require(slim.dataProvider?.data as Data?)
        #expect(bytes.prefix(3).elementsEqual([51, 102, 204]))
    }
}
