import SwiftUI
import UniformTypeIdentifiers

/// "Import List File…" for a list that exists. It never replaces entries silently: it says the numbers first, and offers to add to the list
/// instead. `done` gets the result, to be shown where the import was started.
private struct ListImport: ViewModifier {
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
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
            .choosesFile(for: $groupID, allowedContentTypes: [.plainText, .text, .data]) { id, result in
                switch result {
                case .success(let url): read(url, into: id)
                case .failure(let error): done(id, CommandOutcome(text: errorText(error), failed: true))
                }
            }
            .confirmationDialog(
                Text(verbatim: question.map { tr("Import into %@?", repository.groupName($0.id)) } ?? ""),
                isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), titleVisibility: .visible, presenting: question
            ) { q in
                Button("Add to This List") {
                    apply(q.id) {
                        let (added, rejected) = try repository.addEntries(of: [q.data], to: q.id)
                        return ImportNotice.added(added, rejected: rejected)
                    }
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
            done(id, CommandOutcome(text: text, failed: false))
        } catch { done(id, CommandOutcome(text: errorText(error), failed: true)) }
    }
}

/// What a file chooser was opened for. The chooser closes, and so clears the wish that opened it, before it hands over the file.
struct FileErrand<Purpose> {
    private var opened: Purpose?
    mutating func changed(to purpose: Purpose?) { if let purpose { opened = purpose } }
    /// The purpose of the file that arrived, once.
    mutating func finish() -> Purpose? {
        defer { opened = nil }
        return opened
    }
}

/// A file chooser that is asked for by saying what the file is for.
private struct FileChooser<Purpose: Equatable>: ViewModifier {
    @Binding var purpose: Purpose?
    let types: [UTType]
    let done: (Purpose, Result<URL, any Error>) -> Void
    @State private var errand = FileErrand<Purpose>()

    func body(content: Content) -> some View {
        content
            .onChange(of: purpose, initial: true) { errand.changed(to: purpose) }
            .fileImporter(isPresented: Binding(get: { purpose != nil }, set: { if !$0 { purpose = nil } }), allowedContentTypes: types) { result in
                guard let asked = errand.finish() else { return }
                purpose = nil
                done(asked, result)
            }
    }
}

extension View {
    /// Asks for a file once `purpose` is set, and hands it over together with that purpose.
    func choosesFile<Purpose: Equatable>(
        for purpose: Binding<Purpose?>, allowedContentTypes: [UTType], done: @escaping (Purpose, Result<URL, any Error>) -> Void
    ) -> some View { modifier(FileChooser(purpose: purpose, types: allowedContentTypes, done: done)) }

    /// Imports a file into the list `groupID` names, once it is set.
    func listImport(into groupID: Binding<String?>, done: @escaping (String, CommandOutcome) -> Void) -> some View {
        modifier(ListImport(groupID: groupID, done: done))
    }
}
