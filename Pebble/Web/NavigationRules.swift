import Foundation

/// Where a navigation goes. Pebble stays in the app, links to other sites open
/// in the browser.
struct NavigationRules {
    enum Decision: Equatable { case allow, openOutside, cancel }
    enum Frame { case main, inner, newWindow }

    let address: ServerAddress
    /// Login and "Connect to…" pages of another site have to stay in the app,
    /// because they come back to pebble and need its cookie. Pebble starts them
    /// from these paths; it ends when pebble is shown again.
    private(set) var isSigningIn = false
    private static let signInPaths = ["/v1/api/auth/oidc/authorize", "/v1/api/mcp/oauth/start"]

    init(address: ServerAddress) { self.address = address }

    mutating func decide(_ url: URL?, in frame: Frame, clicked: Bool) -> Decision {
        guard let url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if address.contains(url) {
            if frame == .main { isSigningIn = Self.signInPaths.contains(url.path()) }
            return .allow
        }
        switch scheme {
        case "about": return .allow
        case "blob":
            return address.contains(URL(string: String(url.absoluteString.dropFirst("blob:".count))))
                ? .allow : .cancel
        case "https", "http":
            // Where it goes is decided when the window is made, which takes a tap.
            if frame == .newWindow { return .allow }
            if frame == .inner { return clicked ? .openOutside : .allow }
            if isSigningIn { return scheme == "https" ? .allow : .cancel }
            // A page must not send the person away by itself.
            return clicked ? .openOutside : .cancel
        case "mailto", "tel": return clicked ? .openOutside : .cancel
        default: return .cancel
        }
    }
}
