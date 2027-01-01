import SwiftUI
import PolicyCore

/// One rule in the list: process (first row of a cluster), owner, status, enabled box, verdict, sentence and badges.
struct RuleLine: View {
    let row: RuleRow
    let showProcess: Bool
    let locked: Bool
    /// The editor holds changes to it that are not saved.
    let unsaved: Bool
    /// Not in the list of that very group, where its name heads the page.
    let showGroup: Bool
    let dateText: String?
    /// What the date says: when the rule was last used, or changed.
    let dateName: String
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            processCell.frame(width: 150, alignment: .leading)
            Image(systemName: RuleOwnerInfo.symbol(row.rule.userID)).foregroundStyle(.secondary).frame(width: 20)
                .help(RuleOwnerInfo.title(row.rule.userID)).accessibilityLabel(Text(verbatim: RuleOwnerInfo.title(row.rule.userID)))
            statusIcon.frame(width: 18)
            Toggle(row.processName + ": " + row.summary, isOn: Binding(get: { row.rule.enabled != false }, set: { onToggle($0) }))
                // Not a stop of its own for the Tab key: Space on the row does the same.
                .labelsHidden().toggleStyle(.checkbox).focusable(false).disabled(locked)
                .help(row.active ? "Active" : "Inactive: disabled, in an inactive group or profile, or the filter is off").frame(width: 20)
                // Neither on nor off.
                .opacity(row.expired ? 0 : 1)
            if let kind = row.rule.presentation {
                // The sentence says what it does.
                Image(systemName: kind.symbol).font(.system(size: Theme.FontSize.pt13)).foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
            } else {
                VerdictGlyph(action: row.rule.action)
            }
            Image(systemName: directionSymbol).font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    // The site stands at the end of the sentence, so the sentence takes its room before any badge does.
                    Text(verbatim: row.summary).lineLimit(1).truncationMode(.tail).frame(minWidth: 150, alignment: .leading).layoutPriority(1)
                    Spacer(minLength: 0)
                    if let dateText { Text(verbatim: dateText).font(.caption).foregroundStyle(.secondary).fixedSize() }
                    if unsaved { PillBadge(text: tr("Not saved"), tint: Theme.ask).fixedSize().transition(.card) }
                    extras
                }
                if let n = row.rule.shownNotes { Text(verbatim: n).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }.help(row.status)
        }
        .opacity(row.active || row.expired ? 1 : 0.5)
        .padding(.vertical, Theme.Spacing.pt2).padding(.top, showProcess ? Theme.Spacing.pt4 : 0)
        .motion(.standard, value: unsaved)
        // One element: read piece by piece, a rule was up to ten stops, and one switched off was only paler.
        .accessibilityElement(children: .ignore)
        // All of it is the label: of a table cell VoiceOver does not say the value.
        .accessibilityLabel(Text(verbatim: ([row.processName, row.summary] + spokenFacts).joined(separator: ", ")))
        .accessibilityActions { if !locked { Button(isOn ? "Disable" : "Enable") { onToggle(!isOn) } } }
    }
    private var isOn: Bool { row.rule.enabled != false }
    private var spokenFacts: [String] {
        var facts = row.spokenFacts(owner: RuleOwnerInfo.title(row.rule.userID), showGroup: showGroup)
        if let dateText { facts.append(dateName + ": " + dateText) }
        if unsaved { facts.append(tr("Not saved")) }
        if locked, !row.expired { facts.append(tr("Locked")) }
        return facts
    }

    /// How long it lasts, its profile and its group. What does not fit beside the sentence is left out whole: a badge cut to
    /// one letter says nothing. The hourglass and the inspector still tell it.
    private var extras: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if let t = RuleSummary.lifetimeText(row.rule.lifetime, now: row.now) {
                    Text(verbatim: t).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                profileBadge
                groupBadge
            }
            HStack(spacing: 8) {
                profileBadge
                groupBadge
            }
            profileBadge
            Color.clear.frame(width: 0, height: 0)
        }
    }
    @ViewBuilder private var profileBadge: some View {
        if let p = row.profileName { PillBadge(text: p, tint: Theme.Kind.profile.tint).frame(maxWidth: 110) }
    }
    @ViewBuilder private var groupBadge: some View {
        if showGroup, let g = row.groupName { PillBadge(text: g).frame(maxWidth: 140) }
    }

    @ViewBuilder private var processCell: some View {
        if showProcess {
            HStack(spacing: 6) {
                RuleProcessIcon(pattern: row.rule.process, size: 22)
                Text(verbatim: row.processName).font(.headline).lineLimit(1).truncationMode(.tail)
            }.help(row.rule.process?.path ?? row.rule.process?.codeIdentifier ?? row.processName)
        } else {
            Color.clear.frame(height: 1)
        }
    }
    private var directionSymbol: String {
        switch row.rule.direction {
        case .some(.incoming): "arrow.down.left"
        case .some(.outgoing): "arrow.up.right"
        case .none: "arrow.up.arrow.down"
        }
    }
    @ViewBuilder private var statusIcon: some View {
        if row.expired {
            Image(systemName: "hourglass.bottomhalf.filled").foregroundStyle(.secondary).help("Expired").accessibilityLabel("Expired")
        } else if !row.meta.approved {
            Image(systemName: "circle.fill").font(.system(size: Theme.FontSize.pt8)).foregroundStyle(.blue).help("New").accessibilityLabel("New")
        } else if let kind = row.rule.lifetime?.kind, kind != .forever {
            Image(systemName: "hourglass").foregroundStyle(.secondary).help(RuleSummary.lifetimeText(row.rule.lifetime, now: row.now) ?? tr("Temporary"))
                .accessibilityLabel("Temporary")
        } else if (row.rule.priority ?? 0) > 0 {
            Image(systemName: "arrow.up.circle").foregroundStyle(.secondary).help("Raised priority").accessibilityLabel("Raised priority")
        } else if locked {
            Image(systemName: "lock").foregroundStyle(.secondary).help("Rule editing is turned off in Security settings.").accessibilityLabel("Locked")
        } else {
            Color.clear
        }
    }
}
