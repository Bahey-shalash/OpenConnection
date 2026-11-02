import PolicyWire

/// Always answers the same.
public struct FixedClientOrigin: ClientOriginClassifying {
    public let value: ClientOrigin
    public init(_ value: ClientOrigin) { self.value = value }
    public func origin(ofProcess pid: Int32) -> ClientOrigin { value }
}
