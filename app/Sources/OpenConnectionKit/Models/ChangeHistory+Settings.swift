/// A change of the settings that can be taken back and made again. Each says false when the value was changed again since, and then
/// leaves it alone.
struct SettingStep {
    let back: (inout AppSettings) -> Bool
    let again: (inout AppSettings) -> Bool
}

extension ChangeHistory {
    /// Takes one entry out of a list in Settings, as a step of its own. Undo puts it back where it stood, whatever else was added or removed since.
    func remove<Entry: Equatable>(
        _ entry: Entry, from list: WritableKeyPath<AppSettings, [Entry]>, in store: SettingsStore, name: String, saying text: String
    ) {
        guard let index = store.settings[keyPath: list].firstIndex(of: entry) else { return }
        store.settings[keyPath: list].remove(at: index)
        record(
            name, saying: text,
            SettingStep(
                back: { settings in
                    guard !settings[keyPath: list].contains(entry) else { return false }
                    settings[keyPath: list].insert(entry, at: min(index, settings[keyPath: list].count))
                    return true
                },
                again: { settings in
                    guard let index = settings[keyPath: list].firstIndex(of: entry) else { return false }
                    settings[keyPath: list].remove(at: index)
                    return true
                }))
    }

    /// Takes something out of one value of the settings, as a step of its own. Undo puts the value back unless it was changed again since.
    func remove<Value: Equatable>(
        in store: SettingsStore, at path: WritableKeyPath<AppSettings, Value>, name: String, saying text: String, _ removal: (inout Value) -> Void
    ) {
        let before = store.settings[keyPath: path]
        var after = before
        removal(&after)
        guard after != before else { return }
        store.settings[keyPath: path] = after
        record(name, saying: text, SettingStep(back: Self.swap(path, after, before), again: Self.swap(path, before, after)))
    }

    private static func swap<Value: Equatable>(
        _ path: WritableKeyPath<AppSettings, Value>, _ expected: Value, _ next: Value
    ) -> (inout AppSettings) -> Bool {
        { settings in
            guard settings[keyPath: path] == expected else { return false }
            settings[keyPath: path] = next
            return true
        }
    }
}
