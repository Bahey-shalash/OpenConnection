/// The entries of all blocklists, for whoever asks whether a rule is one: there can be hundreds of thousands, too many for a set of IDs.
struct ListedRules {
    /// How many entries each list has. Empty without a list.
    var counts: [String: Int] = [:]
    /// Those of `ruleIDs` that are entries of a list.
    var among: @MainActor (_ ruleIDs: Set<String>) -> Set<String> = { _ in [] }
}
