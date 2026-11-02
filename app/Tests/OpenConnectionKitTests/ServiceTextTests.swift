import PolicyWire
import Testing

@testable import OpenConnectionKit

/// The reasons the service gives for refusing something, put in plain words.
struct ServiceTextTests {
    @Test("a refusal is described in plain words")
    func refusalIsDescribedInPlainWords() {
        #expect(ServiceText.describe(.unauthorized).contains("administrator"))
        #expect(ServiceText.describe(.invalid("process-running")).contains("still running"))
        #expect(ServiceText.describe(.invalid("statistics-rollback-detected")).contains("rollback"))
        #expect(ServiceText.describe(.invalid("statistics-unavailable")).contains("could not be opened"))
        #expect(ServiceText.describe(.invalid("Invalid hostname for r1")).contains("Invalid hostname for r1"))
        #expect(ServiceText.describe(.revisionConflict(current: 3)).contains("changed elsewhere"))
    }
}
