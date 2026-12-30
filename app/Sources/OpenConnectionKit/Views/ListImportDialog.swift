import SwiftUI
import UniformTypeIdentifiers

/// "Import List File…" for a list that exists. It never replaces entries silently: it says the numbers first, and offers to add to the list
/// instead. `done` gets the result, to be shown where the import was started.
private struct ListImport: ViewModifier {
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
    @Environment(Simulation.self) private var simulation
    /// The list to import into; set it to start.
    @Binding var groupID: String?
    let done: (_ groupID: String, _ outcome: CommandOutcome) -> Void
    private struct Question: Identifiable {
        let id: String
        let data: Data
        let plan: ListImportPlan
    }
    @State private var question: Question?

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: Binding(get: { groupID != nil && question == nil }, set: { if !$0 && question == nil { groupID = nil } }),
                allowedContentTypes: [.plainText, .text, .data]
            ) { result in
                guard let id = groupID, case .success(let url) = result else { return }
                groupID = nil
                read(url, into: id)
            }
            .confirmationDialog(
                Text(verbatim: question.map { tr("Import into %@?", repository.groupName($0.id)) } ?? ""),
                isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), titleVisibility: .visible, presenting: question
            ) { q in
                Button("Add to This List") {
                    apply(q.id) { tr("%lld sites added.", count: try repository.addEntries(q.data, to: q.id)) }
                }
                Button("Replace the List", role: .destructive) { replace(q.id, q.data) }
                Button("Cancel", role: .cancel) {}
            } message: { q in
                Text(
                    verbatim: [
                        tr("Sites in the list: %lld. Sites in the file: %lld.", q.plan.now, q.plan.inFile),
                        tr("Adding brings %lld new ones.", count: q.plan.new),
                        tr("Replacing also removes %lld that are not in the file.", count: q.plan.missing),
                        q.plan.undoWarning
                    ].compactMap { $0 }.joined(separator: " "))
            }
    }
    private func read(_ url: URL, into id: String) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let plan = try repository.listImportPlan(data, into: id)
            if plan.now == 0 { replace(id, data) } else { question = Question(id: id, data: data, plan: plan) }
        } catch { done(id, CommandOutcome(text: errorText(error), failed: true)) }
    }
    private func replace(_ id: String, _ data: Data) {
        apply(id) {
            let r = try repository.importBlocklist(data, name: repository.groupName(id), into: id)
            return ImportNotice.text(imported: r.imported, rejected: r.rejectedLines.count)
        }
    }
    private func apply(_ id: String, _ change: () throws -> String) {
        do {
            let text = try history.perform(tr("Import List File"), change)
            simulation.refresh()
            done(id, CommandOutcome(text: text, failed: false))
        } catch { done(id, CommandOutcome(text: errorText(error), failed: true)) }
    }
}

extension View {
    /// Imports a file into the list `groupID` names, once it is set.
    func listImport(into groupID: Binding<String?>, done: @escaping (String, CommandOutcome) -> Void) -> some View {
        modifier(ListImport(groupID: groupID, done: done))
    }
}
