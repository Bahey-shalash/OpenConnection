import PolicyCore
@testable import OpenConnectionKit
import TrafficStats
import Foundation
import Testing
import SharedTestSupport

/// The destination log: one row per program and server, the CSV, the saved file and the export.
@MainActor struct DestinationLogTests {
    /// Used by the extension files, which cannot declare stored properties.
    let scratch = ScratchFolder("destination-log")
    /// A folder that does not exist yet: the log creates it when it saves.
    private var folder: URL { scratch.url.appendingPathComponent("log", isDirectory: true) }
    private func connection(
        _ id: String, _ path: String = "/Applications/App.app/Contents/MacOS/App", host: String? = "api.example.com", ip: String = "203.0.113.4",
        outcome: MonitorOutcome = .allowed, sent: UInt64 = 10, received: UInt64 = 20, at seconds: TimeInterval = 100
    ) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: path, host: host, remoteAddress: ip, outcome: outcome, firstSeen: Date(timeIntervalSince1970: seconds), sent: sent,
            received: received)
    }

    @Test("there is one row per program and server, counting each connection once")
    func oneRowPerProgramAndServerCountingEachConnectionOnce() {
        let log = DestinationLog(fileURL: nil)
        log.merge([connection("a"), connection("b", outcome: .denied, at: 200)])
        log.merge([connection("a", sent: 15, received: 50)])  // the same connection again, with more bytes
        #expect(log.records.count == 1)
        let r = log.records[0]
        #expect(r.connections == 2)
        #expect(r.denied == 1)
        #expect(r.bytesSent == 25)
        #expect(r.bytesReceived == 70)
        #expect(r.lastOutcome == .denied)
        #expect(r.addresses == ["203.0.113.4"])
        #expect(r.ports == [443])
        log.merge([connection("c", "/usr/bin/curl"), connection("d", host: nil, ip: "198.51.100.7")])
        #expect(log.records.count == 3, "another program, and a server known only by address, get rows of their own")
    }

    @Test("past its limit the log drops the rows seen longest ago and keeps counting the rest")
    func pastItsLimitTheRowsSeenLongestAgoGo() {
        let log = DestinationLog(fileURL: nil, maximumRecords: 10)
        log.merge((0..<11).map { connection("c\($0)", host: "host\($0).example", at: TimeInterval(100 + $0)) })
        #expect(Set(log.records.map(\.destination)) == Set((2..<11).map { "host\($0).example" }), "a tenth goes with the row too many")
        log.merge([connection("again", host: "host5.example", at: 300)])
        #expect(log.records.count == 9)
        #expect(log.records.first { $0.destination == "host5.example" }?.connections == 2, "the row is found again after the others went")
    }

    @Test("the CSV round-trips and quotes what spreadsheets would misread")
    func csvRoundTripsAndQuotesWhatSpreadsheetsWouldMisread() {
        let log = DestinationLog(fileURL: nil)
        log.merge([connection("a", "/Applications/Odd, \"Name\".app/Contents/MacOS/=cmd", host: "x.example")])
        let text = DestinationLog.csv(log.records)
        #expect(text.hasPrefix(DestinationLog.header.joined(separator: ",") + "\n"))
        #expect(text.contains("'=cmd"), "a leading = is neutralised")
        let back = DestinationLog.parse(text)
        #expect(back == log.records)
    }

    @Test("a file saved by a spreadsheet, with a byte order mark and other line ends, reads the same")
    func fileSavedByASpreadsheetReadsTheSame() {
        let log = DestinationLog(fileURL: nil)
        log.merge([connection("a", "/Applications/Odd, \"Name\".app/Contents/MacOS/odd", host: "x.example"), connection("b", host: "y.example")])
        let written = DestinationLog.csv(log.records)
        let read = DestinationLog.parse("\u{feff}" + written.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(read.count == 2)
        #expect(read == DestinationLog.parse(written))
    }

    @Test("absurd amounts in an edited file can still be added up")
    func absurdAmountsInAnEditedFileCanStillBeAddedUp() {
        let log = DestinationLog(fileURL: nil)
        log.merge([connection("a")])
        let edited = DestinationLog.csv(log.records).replacingOccurrences(of: ",1,0,10,20,", with: ",\(Int.max),-4,\(UInt64.max),\(UInt64.max),")
        let row = DestinationLog.parse(edited).first
        #expect(row?.denied == 0)
        let most = DestinationLog.largestAmount
        #expect([row?.bytesSent, row?.bytesReceived, row.map { UInt64($0.connections) }] == [most, most, most])
        #expect(!most.multipliedReportingOverflow(by: 2 * UInt64(DestinationLog.defaultMaximumRecords)).overflow, "every row at the limit")
    }

    @Test("a relaunch keeps the rows and does not count the same connections again")
    func relaunchKeepsTheRowsAndDoesNotCountTheSameConnectionsAgain() throws {
        let url = folder.appendingPathComponent("destinations.csv")
        let first = DestinationLog(fileURL: url)
        first.merge([connection("a"), connection("b")])
        first.saveIfNeeded()
        #expect(first.lastError == nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let second = DestinationLog(fileURL: url)
        #expect(second.records.count == 1)
        #expect(second.records[0].connections == 2)
        second.merge([connection("a", sent: 12, received: 20), connection("e")])
        #expect(second.records[0].connections == 3, "only the new connection is counted")
        #expect(second.records[0].bytesSent == 10 + 10 + 2 + 10)
    }

    @Test("an export writes a copy of the given rows and leaves the log alone")
    func exportWritesACopyOfTheGivenRowsAndLeavesTheLogAlone() throws {
        let folder = try scratch.directory()
        let log = DestinationLog(fileURL: nil)
        log.merge([connection("a", "a.example.com"), connection("b", "b.example.com")])
        let copy = folder.appendingPathComponent("copy.csv")
        try log.export(Array(log.records.prefix(1)), to: copy)
        #expect(DestinationLog.parse(try String(contentsOf: copy, encoding: .utf8)).count == 1)
        let all = folder.appendingPathComponent("all.csv")
        try log.export(to: all)
        #expect(DestinationLog.parse(try String(contentsOf: all, encoding: .utf8)) == log.records)
        #expect(log.records.count == 2)
        #expect(!log.fileExists, "an in-memory log has no file")
        #expect(log.fileURL == nil)
    }

    @Test("clear and save empties the file on disk")
    func clearAndSaveEmptiesTheFileOnDisk() throws {
        let folder = try scratch.directory()
        let url = folder.appendingPathComponent("destinations.csv")
        let log = DestinationLog(fileURL: url)
        log.merge([connection("a", "a.example.com")])
        log.saveIfNeeded()
        #expect(log.fileExists)
        #expect(DestinationLog.parse(try String(contentsOf: url, encoding: .utf8)).count == 1)
        log.clearAndSave()
        #expect(log.records.isEmpty)
        #expect(try String(contentsOf: url, encoding: .utf8) == DestinationLog.header.joined(separator: ",") + "\n")
        #expect(log.displayPath.hasSuffix("destinations.csv"))
    }
}
