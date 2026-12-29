/// The accounts macOS runs its own services under: root, the service accounts (`_mdnsresponder` and the like) and `nobody`. Nobody logs in as
/// one of them, so an administrator answers for their programs and sees their connections.
public enum SystemAccounts {
    /// The first user ID macOS gives to a person.
    private static let firstPerson: UInt32 = 500
    private static let nobody = UInt32(bitPattern: -2)

    public static func contains(_ userID: UInt32) -> Bool { userID < firstPerson || userID == nobody }
}
