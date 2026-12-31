@testable import PolicyCore

extension LSBackupKeys {
    /// Rule keys Little Snitch writes only into backups.
    static let backupOnlyRule = [
        "creationDate", "modificationDate", "owner", "uid", "lifetime", "expiryDate", "origin", "logging", "factoryID", "protected",
        "approved", "hidden", "overrideDueToCodeSignatureIssue", "factoryHelpText", "group", "profile", "lastUsed", "useCount"
    ]
}

extension LSRulesImportReport {
    /// Keys of fields that were reported as unsupported or unknown, for quick inspection.
    var unsupportedKeys: [String] { Array(Set(lossFindings.compactMap(\.key))).sorted() }
}
