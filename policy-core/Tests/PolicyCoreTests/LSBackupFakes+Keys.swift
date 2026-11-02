@testable import PolicyCore

extension LSBackupKeys {
    /// Rule keys the vendor writes only into backups (the "B" column of spec section 4).
    static let backupOnlyRule = [
        "creationDate", "modificationDate", "owner", "uid", "lifetime", "expiryDate", "origin", "logging", "factoryID", "protected",
        "approved", "hidden", "overrideDueToCodeSignatureIssue", "factoryHelpText", "group", "profile", "lastUsed", "useCount"
    ]
}

extension LSRulesImportReport {
    /// Keys of fields that were reported as unsupported or unknown, for quick inspection.
    var unsupportedKeys: [String] { Array(Set(lossFindings.compactMap(\.key))).sorted() }
}
