import Foundation

@testable import DNSResolver

/// A DNS server reachable only through `DNSLinkFactory`. The test decides when a handshake finishes, a question is answered and a
/// connection is lost, so nothing here waits for time to pass.
final class ScriptedDNSServer: DNSLinkFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [ScriptedDNSLink] = []
    /// Whether a new connection is ready at once, and whether it answers each question at once.
    let connects: Bool, answers: Bool
    init(connects: Bool = true, answers: Bool = true) {
        self.connects = connects
        self.answers = answers
    }
    func makeLink(endpoint: ResolverEndpoint) throws -> any DNSLink {
        lock.withLock {
            let link = ScriptedDNSLink(server: self)
            all.append(link)
            return link
        }
    }
    var links: [ScriptedDNSLink] { lock.withLock { all } }
}

final class ScriptedDNSLink: DNSLink, @unchecked Sendable {
    private let server: ScriptedDNSServer
    private let lock = NSLock()
    private var queue: DispatchQueue?
    private var handler: (@Sendable (DNSLinkEvent) -> Void)?
    private var questions: [(tag: Int, query: Data)] = [], closed = false
    init(server: ScriptedDNSServer) { self.server = server }

    /// What was asked on this connection, in order.
    var asked: [Data] { lock.withLock { questions.map(\.query) } }
    var isClosed: Bool { lock.withLock { closed } }

    func start(queue: DispatchQueue, handler: @escaping @Sendable (DNSLinkEvent) -> Void) {
        lock.withLock {
            self.queue = queue
            self.handler = handler
        }
        if server.connects { send(.ready) }
    }
    func ask(_ query: Data, tag: Int) {
        let position = lock.withLock {
            questions.append((tag, query))
            return questions.count - 1
        }
        if server.answers { answer(position) }
    }
    func close() { lock.withLock { closed = true } }

    /// The server answers question number `position` on this connection.
    func answer(_ position: Int) {
        let question = lock.withLock { questions[position] }
        send(.answer(tag: question.tag, queryPacket(id: UInt16(question.query[0]) << 8 | UInt16(question.query[1]), response: true)))
    }
    /// Delivered even after `close`, like a callback that was already on its way.
    func send(_ event: DNSLinkEvent) {
        let (queue, handler) = lock.withLock { (self.queue, self.handler) }
        queue?.async { handler?(event) }
    }
}
