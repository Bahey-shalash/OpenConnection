import Foundation
import Testing
@testable import PolicyCore

/// The policy file's JSON: what is read, what is refused and that writing it gives the same file back.
struct PolicyFileTests {
    static let valid = """
        {"schemaVersion": 1, "mode": "enforce", "profiles": {"everyday": ["privacy"], "off": []},
         "denyLists": [{"id": "privacy", "path": "lists/privacy.txt", "format": "domain-subset-v1"},
            {"id": "hosts", "path": "hosts.txt", "format": "hosts-v1"}],
         "exceptions": [{"id": "keep", "domain": "Login.Example.test", "lists": ["privacy"], "profiles": ["everyday"], "expiresAt": "2030-01-31T10:00:00Z"},
                        {"id": "wide", "domain": "cdn.example.test", "lists": ["privacy", "hosts"], "includesSubdomains": true}]}
        """

    @Test("a policy file is read and written without loss")
    func aPolicyFileIsReadAndWritten() throws {
        let file = try PolicyFile(parsing: Data(Self.valid.utf8))
        #expect(file.mode == .enforce)
        #expect(file.profiles == ["everyday": ["privacy"], "off": []])
        #expect(file.lists.map(\.format) == [.domains, .hosts])
        #expect(file.exceptions.map(\.domain) == ["login.example.test", "cdn.example.test"])
        #expect(file.exceptions.map(\.expiresAt) == [Date(timeIntervalSince1970: 1_896_084_000), nil])
        #expect(file.exceptions.map(\.includesSubdomains) == [false, true])
        #expect(file.exceptions.last?.profiles == nil)
        #expect(try PolicyFile(parsing: file.serialized()) == file)
    }

    struct Refusal: Sendable, CustomTestStringConvertible {
        let old: String
        let new: String
        let problem: String
        var testDescription: String { "\(old) -> \(new)" }
        init(_ old: String, _ new: String, _ problem: String) {
            self.old = old
            self.new = new
            self.problem = problem
        }
    }
    static let refusals: [Refusal] = [
        Refusal(#""schemaVersion": 1"#, #""schemaVersion": 2"#, "only version 1"), Refusal(#""schemaVersion": 1"#, #""schemaVersion": "1""#, "only version 1"),
        Refusal(#""enforce""#, #""live""#, "mode: unknown value"), Refusal(#""mode""#, #""extra": 1, "mode""#, "unknown key 'extra'"),
        Refusal(#""mode": "enforce""#, #""mode": "enforce", "mode": "preview""#, "duplicate key"),
        Refusal(#""mode": "enforce", "#, "", "'mode' is missing"), Refusal(#""id": "hosts""#, #""id": "privacy""#, "'privacy' is there twice"),
        Refusal(#""hosts.txt""#, #""lists/privacy.txt""#, "path 'lists/privacy.txt' is there twice"),
        Refusal(#""hosts.txt""#, #""/etc/hosts.txt""#, "denyLists[1].path"), Refusal(#""hosts.txt""#, #""../hosts.txt""#, "denyLists[1].path"),
        Refusal(#""hosts.txt""#, #""a/../../hosts.txt""#, "denyLists[1].path"), Refusal(#""hosts.txt""#, #""a//hosts.txt""#, "denyLists[1].path"),
        Refusal(#""hosts.txt""#, #""hosts""#, "denyLists[1].path"), Refusal(#""hosts.txt""#, #"".txt""#, "denyLists[1].path"),
        Refusal(#""hosts-v1""#, #""hosts-v2""#, "denyLists[1].format"), Refusal(#""id": "hosts""#, #""id": "Hosts""#, "an ID is needed"),
        Refusal(#"["privacy"], "off""#, #"["other"], "off""#, "there is no list 'other'"),
        Refusal(#""profiles": ["everyday"]"#, #""profiles": ["night"]"#, "there is no profile 'night'"),
        Refusal(#""profiles": ["everyday"]"#, #""profiles": []"#, "at least one profile"),
        Refusal(#"["privacy", "hosts"]"#, "[]", "at least one list"), Refusal(#""id": "wide""#, #""id": "keep""#, "'keep' is there twice"),
        Refusal("2030-01-31T10:00:00Z", "2030-04-32T10:00:00Z", "a date that exists"),
        Refusal("2030-01-31T10:00:00Z", "2030-02-29T10:00:00Z", "a date that exists"),
        Refusal("2030-01-31T10:00:00Z", "2030-01-31T24:00:00Z", "a date that exists"),
        Refusal("2030-01-31T10:00:00Z", "2030-01-31 10:00:00Z", "a date that exists"),
        Refusal("2030-01-31T10:00:00Z", "2030-01-31T10:00:00+01:00", "a date that exists"),
        Refusal("Login.Example.test", "test", "a host name with a dot"), Refusal("Login.Example.test", "192.0.2.1", "a host name with a dot"),
        Refusal("Login.Example.test", "*.example.test", "a host name with a dot"),
        Refusal("\"includesSubdomains\": true", "\"includesSubdomains\": 1", "true or false")
    ]
    @Test("a wrong policy file is refused with the place of the mistake", arguments: refusals)
    func aWrongPolicyFileIsRefused(_ row: Refusal) throws {
        try #require(Self.valid.contains(row.old))
        let text = Self.valid.replacingOccurrences(of: row.old, with: row.new)
        let error = try #require(throws: PolicyFileError.self) { try PolicyFile(parsing: Data(text.utf8)) }
        #expect(error.description.contains(row.problem), "\(error)")
    }

    @Test("a file over a limit is refused")
    func aFileOverALimitIsRefused() throws {
        let lists = (0...128).map { #"{"id": "l\#($0)", "path": "l\#($0).txt", "format": "hosts-v1"}"# }.joined(separator: ",")
        let many = #"{"schemaVersion": 1, "mode": "preview", "profiles": {}, "denyLists": [\#(lists)], "exceptions": []}"#
        #expect(throws: PolicyFileError.self) { try PolicyFile(parsing: Data(many.utf8)) }
        let long = Self.valid + String(repeating: " ", count: PolicyFile.maximumBytes)
        #expect(throws: PolicyFileError.self) { try PolicyFile(parsing: Data(long.utf8)) }
    }

    @Test("a list keeps the line of each name and refuses to be empty")
    func aListKeepsTheLineOfEachName() throws {
        let source = PolicyFile.List(id: "l", path: "l.txt", format: .hosts)
        let text = "# list\r\nb.example\r\n0.0.0.0 a.example c.example\r\nB.example.\r\nbad..name\r\n@@||c.example^\r\n"
        let list = try PolicyFileList(source, data: Data(text.utf8))
        #expect(list.names == ["a.example", "b.example"])
        #expect(list.lines == ["b.example": 2, "a.example": 3])
        #expect(list.repeatedLines == [4])
        #expect(list.rejectedLines == [5])
        #expect(list.removedByList == 1)
        for empty in ["", "# nothing\n", "bad..name\n"] { #expect(throws: PolicyFileError.self) { try PolicyFileList(source, data: Data(empty.utf8)) } }
        #expect(throws: PolicyFileError.self) { try PolicyFileList(source, data: Data([0xFF, 0xFE, 0x00])) }
    }
}
