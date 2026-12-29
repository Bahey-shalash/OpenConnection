import PolicyCore

extension PolicyFilePlan {
    /// The change as the service is asked for it: new profiles first, because the lists name them. A list whose names stay the same sends none.
    public var operations: [ConfigurationOperation] {
        var operations = newProfiles.map(ConfigurationOperation.upsertProfile)
        for change in lists where change.isChange {
            let sameNames = !change.isNew && change.added.isEmpty && change.removed.isEmpty
            operations.append(sameNames ? .upsertGroup(change.group) : .replaceNameList(group: change.group, names: change.list.names))
        }
        return operations + removedLists.map { .deleteGroup(id: $0.id, deleteRules: true) }
    }

    /// The revision-checked request for exactly this change, or nil when it is longer than the service takes at once.
    public func change(of revision: UInt64) throws -> ConfigurationChange? {
        let change = ConfigurationChange(expectedRevision: revision, operations: operations)
        return try WireCoding.encoder.encode(change).count <= ConfigurationWire.maximumRequestBytes ? change : nil
    }
}
