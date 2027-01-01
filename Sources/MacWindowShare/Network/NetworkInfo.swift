import Foundation
import Network
import Darwin

/// Parses the manual-connect field: `host:port`.
enum ManualEndpoint {
    static func parse(_ input: String) -> NWEndpoint? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              let portValue = UInt16(parts[1]),
              portValue > 0,
              let port = NWEndpoint.Port(rawValue: portValue) else {
            return nil
        }
        return .hostPort(host: NWEndpoint.Host(String(parts[0])), port: port)
    }
}

enum NetworkInfo {
    static func displayAddress(ip: String, port: NWEndpoint.Port?) -> String {
        if let port {
            return "\(ip):\(port)"
        }
        return ip
    }

    /// Best-effort LAN IPv4 address of an active `en*` interface.
    static func localIPv4Address() -> String? {
        var address: String?
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return nil }
        defer { freeifaddrs(interfaces) }

        var pointer = interfaces
        while let current = pointer {
            let interface = current.pointee
            if let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name.hasPrefix("en") {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                             &host, socklen_t(host.count),
                                             nil, 0, NI_NUMERICHOST)
                    if result == 0 {
                        let value = String(cString: host)
                        if !value.hasPrefix("127.") && !value.hasPrefix("169.254.") {
                            address = value
                        }
                    }
                }
            }
            pointer = interface.ifa_next
        }
        return address
    }
}