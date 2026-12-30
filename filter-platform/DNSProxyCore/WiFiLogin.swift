/// The login page of a Wi-Fi, as in a hotel. Until somebody has logged in, only the network's own DNS server can be reached, and the page often
/// has a name that only that server knows. With these lookups encrypted, macOS would never show its login window.
public enum WiFiLogin {
    /// What macOS looks up on every new network to find out whether there is a login page. Every Mac asks for it, so it tells nothing.
    /// The second name is what Apple's own servers call the first: a simple router answers with that alias alone, and macOS then asks for it.
    static let checkNames = [DNSDomain("captive.apple.com")!, DNSDomain("captive.g.aaplimg.com")!]
    /// The programs that show the page and look for it. A program that takes such a name for itself exposes only its own lookups.
    private static let identifiers: Set<String> = ["com.apple.CaptiveNetworkAssistant", "com.apple.captiveagent"]
    public static func isLoginWindow(_ signingIdentifier: String) -> Bool { identifiers.contains(signingIdentifier) }
}
