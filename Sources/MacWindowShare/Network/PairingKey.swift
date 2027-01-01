import Foundation
import Network
import Security

/// A fresh 128-bit secret for each session. Never put it in the Bonjour record.
public struct PairingKey: Sendable, Equatable {
    private let bytes: [UInt8]

    public init() {
        var generator = SystemRandomNumberGenerator()
        bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    public init?(code: String) {
        let digits = code.utf8.filter { $0 != 45 && $0 != 32 && $0 != 10 && $0 != 13 }
        guard digits.count == 32 else { return nil }
        var result: [UInt8] = []
        for i in stride(from: 0, to: digits.count, by: 2) {
            let pair = String(decoding: digits[i...i+1], as: UTF8.self)
            guard pair.allSatisfy({ $0.isHexDigit }),
                  let byte = UInt8(pair, radix: 16) else { return nil }
            result.append(byte)
        }
        bytes = result
    }

    public var code: String {
        stride(from: 0, to: bytes.count, by: 4).map { i in
            bytes[i..<i+4].map { String(format: "%02X", $0) }.joined()
        }.joined(separator: "-")
    }

    func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let secret = bytes.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Array("MacWindowShare-v2".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, identity as __DispatchData)
        // TLS_PSK_WITH_AES_128_GCM_SHA256, RFC 5487.
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00A8)!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }
}
