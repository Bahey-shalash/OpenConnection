import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

struct HandleSinkTests {
    private let scratch = ScratchFolder("handle-sink")

    /// A handle that refuses writes: the file is open for reading only.
    private func refusing() throws -> FileHandle {
        let file = try scratch.directory().appendingPathComponent("out")
        try Data().write(to: file)
        return try FileHandle(forReadingFrom: file)
    }

    @Test("what is written arrives, and nothing is reported")
    func whatIsWrittenArrives() throws {
        let file = try scratch.directory().appendingPathComponent("out")
        try Data().write(to: file)
        let sink = HandleSink(try FileHandle(forWritingTo: file))
        sink.write("one ")
        sink.write("two")
        #expect(sink.failure == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "one two")
    }

    @Test("a command whose output cannot be written fails, and says so")
    func aCommandWhoseOutputCannotBeWrittenFails() async throws {
        let errors = BufferSink()
        var environment = makeEnvironment(FakeService(), err: errors)
        environment.stdout = HandleSink(try refusing())
        #expect(await CLI.run(["--version"], env: environment) == 1)
        #expect(errors.text.hasPrefix("openconnection: the output is not complete: "))
    }
}
