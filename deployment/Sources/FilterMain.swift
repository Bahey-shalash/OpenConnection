import Foundation
import NetworkExtension
import Darwin

@main enum OpenConnectionFilterMain {
    static func main() {
        NEProvider.startSystemExtensionMode()
        dispatchMain()
    }
}
