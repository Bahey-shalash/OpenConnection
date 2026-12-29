import PolicyWire

/// Always answers the same.
public struct FixedClientOrigin: ClientOriginClassifying {
    public let value: ClientOrigin
    public let directPin: PeerCodePin?
    public init(_ value: ClientOrigin, directPin: PeerCodePin? = nil) {
        self.value = value
        self.directPin = directPin
    }
    public func origin(ofProcess pid: Int32) -> ClientOrigin { value }
}
