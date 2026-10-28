import Foundation

extension AppModel {
    /// Asks the main window to show Rules filtered to a program name. The request is kept on the model until the window consumes
    /// it, so it still works when that window is closed and gets created by the `openWindow` call that follows (BUG-ACT-04).
    func showRules(for name: String) {
        ruleSearchRequest = name
        navigation = NavigationRequest(target: .rules(.all))
    }
}
