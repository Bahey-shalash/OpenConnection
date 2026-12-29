import Foundation

/// A list exception as the extension writes it, with its date in ISO 8601 like every other date of the backup.
struct BackupListException: Encodable {
    let id: String
    let name: String
    let includesSubdomains: Bool?
    let profiles: [String]?
    let expiresAt: String?
    init(_ exception: ListException) {
        id = exception.id
        name = exception.name
        includesSubdomains = exception.includesSubdomains
        profiles = exception.profiles
        expiresAt = exception.expiresAt.map { $0.formatted(.iso8601) }
    }
}
