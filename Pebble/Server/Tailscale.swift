import Darwin

enum Tailscale {
    /// 100.64.0.0/10, the addresses Tailscale gives out.
    static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, !parts.contains(nil), let second = parts[1] else { return false }
        return parts[0] == 100 && (64...127).contains(second)
    }

    /// Whether a VPN with a Tailscale address is up on this device.
    static var isOn: Bool {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return false }
        defer { freeifaddrs(first) }
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let entry = entry?.pointee, let address = entry.ifa_addr,
                address.pointee.sa_family == UInt8(AF_INET), String(cString: entry.ifa_name).hasPrefix("utun")
            else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(
                address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST)
            if isAddress(text.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }) { return true }
        }
        return false
    }
}
