import Foundation

/// Where pebble is. Only `https`, except `localhost` (docs/SAFETY.md, rule 4).
struct ServerAddress: Equatable, Sendable {
    enum Problem: Error, Equatable {
        case empty, notHTTPS, invalid

        var message: String {
            switch self {
            case .empty: "Enter the address of your pebble."
            case .notHTTPS: "The address has to start with https://."
            case .invalid: "This is not a web address."
            }
        }
    }

    /// The root page, ending in "/".
    let url: URL
    let scheme: String
    let host: String
    let port: Int

    init(_ text: String) throws(Problem) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw .empty }
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), parts.user == nil, parts.password == nil,
            let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty
        else { throw .invalid }
        guard scheme == "https" || (scheme == "http" && host == "localhost") else {
            throw scheme == "http" ? .notHTTPS : .invalid
        }
        var root = URLComponents()
        root.scheme = scheme
        root.host = host
        root.port = parts.port
        root.path = "/"
        guard let url = root.url else { throw .invalid }
        self.url = url
        self.scheme = scheme
        self.host = host
        port = parts.port ?? Self.defaultPort(scheme)
    }

    func contains(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme, let host = url.host(percentEncoded: false) else { return false }
        return contains(scheme: scheme, host: host, port: url.port ?? 0)
    }

    /// `port` 0 is the default port, as in `WKSecurityOrigin`.
    func contains(scheme: String, host: String, port: Int) -> Bool {
        let scheme = scheme.lowercased()
        return scheme == self.scheme && host.lowercased() == self.host
            && (port == 0 ? Self.defaultPort(scheme) : port) == self.port
    }

    var health: URL { url.appending(path: "health") }

    var deviceSocket: URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.scheme = scheme == "https" ? "wss" : "ws"
        parts.path = "/v1/api/devices/connect"
        return parts.url!
    }

    static let loginName = "turnstone_auth_console"

    /// Whether this cookie is pebble's login for exactly this host.
    func isLogin(_ cookie: HTTPCookie) -> Bool {
        cookie.name == Self.loginName && cookie.domain.lowercased() == host
            && (cookie.expiresDate ?? .distantFuture) > .now
    }

    /// Looks like a Tailscale name or address, to give better advice.
    var isTailscale: Bool {
        host.hasSuffix(".ts.net") || !host.contains(".") && host != "localhost" || Tailscale.isAddress(host)
    }

    private static func defaultPort(_ scheme: String) -> Int { scheme == "http" ? 80 : 443 }
}
