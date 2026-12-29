import AgentClient
import FileSystemPort
import Foundation
import OpenConnectionUpdater
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// What a person reads when something failed.
@Suite("Error texts") struct ErrorTextTests {
    private enum Unnamed: Error { case somethingInternal }
    private struct Spoken: LocalizedError { var errorDescription: String? { "The list is empty." } }

    @Test(
        "a failed call to the background service is a sentence, not the name of the case",
        arguments: [
            (AgentClientError.timedOut, "The background service took too long to answer."),
            (.disconnected, "The background service is not answering."), (.interrupted, "The background service is not answering."),
            (.service(.stopped), "The service is shutting down."), (.remote("Question is gone"), "Question is gone")
        ])
    func serviceErrors(error: AgentClientError, text: String) { #expect(errorText(error) == text) }

    @Test(
        "a file problem says what is wrong with the file or the disk",
        arguments: [
            (FileSystemError.notFound("/a"), "The file is not there."), (.permissionDenied("/a"), "macOS does not let OpenConnection use this file."),
            (.io("/a", code: ENOSPC), "The disk is full."), (.io("/a", code: EIO), "The file could not be read or written. (Input/output error)")
        ])
    func fileErrors(error: FileSystemError, text: String) { #expect(errorText(error) == text) }

    @Test(
        "macOS's bare numbers for the installed parts become sentences",
        arguments: [
            ("OSSystemExtensionErrorDomain", 13, "administrator's permission"), ("OSSystemExtensionErrorDomain", 3, "Applications folder"),
            ("OSSystemExtensionErrorDomain", 8, "OSSystemExtensionErrorDomain 8"), ("NEFilterErrorDomain", 5, "Choose Allow"),
            ("NEDNSProxyErrorDomain", 4, "did not let OpenConnection remove")
        ])
    func installErrors(domain: String, code: Int, part: String) {
        #expect(errorText(NSError(domain: domain, code: code)).contains(part))
    }

    @Test("a number of macOS without words of its own keeps the system's text")
    func unknownSystemError() {
        let error = NSError(domain: "Elsewhere", code: 7, userInfo: [NSLocalizedDescriptionKey: "It rained."])
        #expect(errorText(error) == "It rained.")
    }

    @Test("a damaged file is called damaged")
    func damagedData() {
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([Int].self, from: Data("{".utf8)) }
        do { _ = try JSONDecoder().decode([Int].self, from: Data("{".utf8)) } catch { #expect(errorText(error).contains("damaged")) }
    }

    @Test("an update that cannot be proven genuine says that nothing was installed", arguments: [UpdateError.hashMismatch, .invalidFeedSignature, .staleFeed])
    func refusedUpdates(error: UpdateError) { #expect(errorText(error).contains("nothing was installed")) }

    @Test("an error that brings its own sentence keeps it")
    func ownSentence() {
        #expect(errorText(StoreError.locked) == "Rule editing is turned off in Security settings.")
        #expect(errorText(Spoken()) == "The list is empty.")
        #expect(errorText(PolicyError.invalid("Empty address set")) == "This was not accepted, because part of it is not valid. (Empty address set)")
    }

    @Test("an error nobody wrote words for says so, with its name for a report")
    func unnamedError() {
        #expect(errorText(Unnamed.somethingInternal) == "Something went wrong inside OpenConnection. (somethingInternal)")
    }
}
