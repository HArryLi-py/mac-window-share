import Testing
import Network
@testable import MacWindowShare

@Suite struct ManualEndpointTests {

    @Test func parsesHostAndPort() {
        let endpoint = ManualEndpoint.parse("192.168.1.5:59002")
        guard case .hostPort(let host, let port) = endpoint else {
            Issue.record("expected hostPort endpoint")
            return
        }
        #expect(host == "192.168.1.5")
        #expect(port.rawValue == 59002)
    }

    @Test func rejectsMalformedInput() {
        #expect(ManualEndpoint.parse("") == nil)
        #expect(ManualEndpoint.parse("192.168.1.5") == nil)
        #expect(ManualEndpoint.parse("192.168.1.5:notaport") == nil)
        #expect(ManualEndpoint.parse(":59002") == nil)
        #expect(ManualEndpoint.parse("192.168.1.5:0") == nil)
    }

    @Test func trimsWhitespace() {
        #expect(ManualEndpoint.parse(" 10.0.0.2:59002 ") != nil)
    }
}

@Suite struct DisplayAddressTests {
    @Test func addressIncludesPortWhenKnown() {
        #expect(NetworkInfo.displayAddress(ip: "192.168.1.5", port: nil) == "192.168.1.5")
        #expect(NetworkInfo.displayAddress(ip: "192.168.1.5",
                                           port: NWEndpoint.Port(rawValue: 59002)) == "192.168.1.5:59002")
    }
}
