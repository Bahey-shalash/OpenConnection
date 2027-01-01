import Testing

@testable import DaemonHost

struct LoginSessionsTests {
    /// As macOS 27 writes it, with one person in front and one behind a fast user switch.
    @Test("everybody with a session counts, not only who is in front")
    func everybodyWithASession() {
        let sessions: [[String: Any]] = [
            ["kCGSSessionUserIDKey": 501, "kCGSSessionOnConsoleKey": false, "kCGSessionLoginDoneKey": true],
            ["kCGSSessionUserIDKey": 502, "kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true]
        ]
        #expect(SystemLoginSessions.people(in: ["UID": 502, "Name": "someone", "SessionInfo": sessions]) == [501, 502])
        #expect(SystemLoginSessions.people(in: ["SessionInfo": [[String: Any]]()]) == [])
        #expect(SystemLoginSessions.people(in: ["UID": 502]) == nil, "not known, which is not nobody")
    }
}
