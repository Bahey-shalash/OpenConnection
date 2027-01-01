import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The columns of History in the room there is.
struct HistoryColumnsTests {
    private let usual = Set(HistoryColumns.opening.keys).subtracting(["blocked", "firstSeen"])
    /// What SwiftUI saves for three columns, as read from a Mac.
    private func saved(app: Int, site: Int, rules: Int) throws -> TableColumnCustomization<DestinationRow> {
        func column(_ id: String, _ width: Int) -> String {
            #"{"base":{"explicit":{"_0":"\#(id)"}}},{"currentWidth":\#(width),"visibility":{"hidden":{}}}"#
        }
        let text = #"{"perColumnState":[\#([column("app", app), column("site", site), column("rules", rules)].joined(separator: ","))]}"#
        return try JSONDecoder().decode(TableColumnCustomization<DestinationRow>.self, from: Data(text.utf8))
    }
    private func text(_ columns: TableColumnCustomization<DestinationRow>) throws -> String {
        String(decoding: try JSONEncoder().encode(columns), as: UTF8.self)
    }

    @Test("the usual columns fit the smallest window, and a shorter room leaves out what the details say too")
    func columnsGiveWay() {
        #expect(HistoryColumns.leftOut(of: usual, room: 876).isEmpty)
        #expect(HistoryColumns.leftOut(of: usual, room: 636) == ["data", "lastSeen"], "the details are open in the window as it first opens")
        for room in stride(from: 480.0, through: 1400, by: 20) {
            let shown = usual.subtracting(HistoryColumns.leftOut(of: usual, room: room))
            #expect(HistoryColumns.total(shown.compactMap { HistoryColumns.opening[$0] }) <= room)
            #expect(shown.isSuperset(of: ["verdict", "app", "site", "rules"]))
        }
    }

    @Test("widths saved in a wider window are forgotten in a smaller one, and the choice of columns stays")
    func widthsThatDoNotFitAreForgotten() throws {
        let wide = try saved(app: 250, site: 254, rules: 82)
        let fitted = HistoryColumns.fitting(wide, shown: ["app", "site", "rules"], room: 500)
        #expect(try !text(fitted).contains("currentWidth"))
        #expect(fitted[visibility: "site"] == .hidden)
    }

    @Test("widths that fit stay as the person set them, and a column that is not shown does not count")
    func widthsThatFitStay() throws {
        let set = try saved(app: 250, site: 254, rules: 82)
        #expect(try text(HistoryColumns.fitting(set, shown: ["app", "site", "rules"], room: 700)).contains("250"))
        #expect(try text(HistoryColumns.fitting(set, shown: ["app", "rules"], room: 500)).contains("250"))
    }
}
