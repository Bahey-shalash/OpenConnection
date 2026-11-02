@testable import ProcessIdentityBoundary

/// Which case an outcome is, for tests that do not care about the status it carries.
extension RequirementOutcome {
    var isSatisfied: Bool { self == .satisfied }
    var isUnsatisfied: Bool { if case .unsatisfied = self { true } else { false } }
    var isMalformed: Bool { if case .malformedRequirement = self { true } else { false } }
    var isIndeterminate: Bool { if case .indeterminate = self { true } else { false } }
}
