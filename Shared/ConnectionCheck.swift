import Foundation

/// What is wrong, or not, with the connection to an address.
enum ConnectionCheck: Equatable, Sendable {
    case pebble, offline, tailscaleOff, unknownName, noAnswer, badCertificate, serverDown, notPebble

    var message: String {
        switch self {
        case .pebble: "Connected. This is a pebble."
        case .offline: "This device is offline."
        case .tailscaleOff: "Tailscale is off on this device. Switch it on in the Tailscale app."
        case .unknownName: "No server has this name. Check the address."
        case .noAnswer: "The server does not answer. Check that it is running and that the address is right."
        case .badCertificate: "The server has no valid certificate for this address, so the connection is not safe."
        case .serverDown: "The server answers, but pebble is not running on it."
        case .notPebble: "There is a server at this address, but it is not a pebble."
        }
    }

    init(_ error: any Error, address: ServerAddress, tailscaleOn: Bool) {
        let code = (error as? URLError)?.code ?? URLError.Code(rawValue: (error as NSError).code)
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            self = .offline
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
            .serverCertificateHasUnknownRoot, .secureConnectionFailed:
            self = .badCertificate
        case _ where address.isTailscale && !tailscaleOn:
            self = .tailscaleOff
        case .cannotFindHost, .dnsLookupFailed:
            self = .unknownName
        case .badServerResponse, .cannotParseResponse:
            self = .notPebble
        default:
            self = .noAnswer
        }
    }

    init(status: Int, body: Data) {
        struct Health: Decodable { var service: String }
        if (502...504).contains(status) {
            self = .serverDown
        } else if status == 200, (try? JSONDecoder().decode(Health.self, from: body))?.service == "pebble-console" {
            self = .pebble
        } else {
            self = .notPebble
        }
    }

    /// Asks the server. No login is sent.
    static func run(_ address: ServerAddress) async -> ConnectionCheck {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (body, response) = try await session.data(from: address.health)
            return ConnectionCheck(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: body)
        } catch {
            return ConnectionCheck(error, address: address, tailscaleOn: Tailscale.isOn)
        }
    }
}

/// Requests go to the configured address or nowhere.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
