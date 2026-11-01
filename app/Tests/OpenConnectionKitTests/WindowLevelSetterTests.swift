import AppKit
import PortsTestSupport
import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing

/// "Keep the monitor above other windows" sets the window level of the Monitor window.
@MainActor struct WindowLevelSetterTests {
    @Test("the setting chooses the window level")
    func settingChoosesTheWindowLevel() {
        #expect(WindowLevelSetter.level(floating: true) == .floating)
        #expect(WindowLevelSetter.level(floating: false) == .normal)
    }
}
