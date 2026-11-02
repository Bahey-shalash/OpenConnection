import Foundation
import Testing

@testable import DNSResolver

// HTTP/1.1 keep-alive: when a connection may carry the next exchange.

extension HTTP1DoHSessionTests {
    private func keepAliveHead(_ extra: String = "", version: String = "HTTP/1.1") -> Data {
        Data("\(version) 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: \(dnsBody.count)\r\n\(extra)\r\n".utf8)
    }
    private func keepAliveRun(_ response: Data, endOfStream: Bool = false) throws -> DoHSessionProgress {
        var session = HTTP1DoHSession(target: target, query: queryPacket(id: 0), keepAlive: true)
        _ = try session.begin()
        return try session.receive(response, endOfStream: endOfStream)
    }

    @Test("a keep-alive request does not ask for the connection to close")
    func keepAliveRequestDoesNotAskForClose() throws {
        var session = HTTP1DoHSession(target: target, query: queryPacket(id: 0), keepAlive: true)
        #expect(!String(decoding: try session.begin(), as: UTF8.self).lowercased().contains("connection:"))
        var oneShot = HTTP1DoHSession(target: target, query: queryPacket(id: 0))
        #expect(String(decoding: try oneShot.begin(), as: UTF8.self).contains("Connection: close\r\n"))
    }

    @Test("a connection is reusable only when the response is self-delimited and not closing")
    func connectionIsReusableOnlyWhenTheResponseIsSelfDelimitedAndNotClosing() throws {
        #expect(try keepAliveRun(keepAliveHead() + dnsBody).connectionReusable)
        #expect(try keepAliveRun(keepAliveHead("Connection: keep-alive\r\n") + dnsBody).connectionReusable)
        #expect(!(try keepAliveRun(keepAliveHead("Connection: close\r\n") + dnsBody).connectionReusable))
        #expect(!(try keepAliveRun(keepAliveHead("connection: Upgrade, Close\r\n") + dnsBody).connectionReusable))
        #expect(!(try keepAliveRun(keepAliveHead(version: "HTTP/1.0") + dnsBody).connectionReusable), "HTTP/1.0 is not relied on for persistence")
        #expect(!(try keepAliveRun(keepAliveHead() + dnsBody + Data("extra".utf8)).connectionReusable), "bytes after the response")
        #expect(!(try keepAliveRun(keepAliveHead() + dnsBody, endOfStream: true).connectionReusable), "the server hung up with its answer")
        let chunked =
            Data("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nTransfer-Encoding: chunked\r\n\r\n\(String(dnsBody.count, radix: 16))\r\n".utf8)
            + dnsBody + Data("\r\n0\r\n\r\n".utf8)
        #expect(try keepAliveRun(chunked).connectionReusable)
        let untilClose = try keepAliveRun(Data("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\n\r\n".utf8) + dnsBody, endOfStream: true)
        #expect(untilClose.response == dnsBody)
        #expect(!untilClose.connectionReusable)
    }
}
