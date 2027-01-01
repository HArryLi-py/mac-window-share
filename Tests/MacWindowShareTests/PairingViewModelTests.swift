import Testing
import Network
@testable import MacWindowShare

@Suite @MainActor struct PairingViewModelTests {

    private func endpoint(_ name: String) -> NWEndpoint {
        .service(name: name, type: "_macwindowshare-v2._tcp",
                 domain: "local.", interface: nil)
    }

    @Test func discoveredPeersAreDeduplicated() {
        let model = PairingListModel()
        model.upsert(endpoint: endpoint("Mac"), name: "Mac")
        model.upsert(endpoint: endpoint("Mac"), name: "Mac")
        #expect(model.peers.count == 1)
    }

    @Test func distinctPeersAreKept() {
        let model = PairingListModel()
        model.upsert(endpoint: endpoint("Alpha"), name: "Alpha")
        model.upsert(endpoint: endpoint("Beta"), name: "Beta")
        #expect(model.peers.count == 2)
    }

    @Test func clearRemovesAllPeers() {
        let model = PairingListModel()
        model.upsert(endpoint: endpoint("Alpha"), name: "Alpha")
        model.clear()
        #expect(model.peers.isEmpty)
    }
}
@Suite @MainActor struct PairingIdentityTests {
    private func endpoint(_ name: String) -> NWEndpoint {
        .service(name: name, type: "_macwindowshare-v2._tcp", domain: "local.", interface: nil)
    }

    @Test func sameDisplayNameDifferentEndpointsAreKept() {
        let model = PairingListModel()
        model.upsert(endpoint: endpoint("alpha"), name: "Mac")
        model.upsert(endpoint: endpoint("beta"), name: "Mac")
        #expect(model.peers.count == 2)
    }

    @Test func replacePrunesStalePeers() {
        let model = PairingListModel()
        model.upsert(endpoint: endpoint("alpha"), name: "Alpha")
        model.replace(with: [(endpoint: endpoint("beta"), name: "Beta")])
        #expect(model.peers.count == 1)
        #expect(model.peers.first?.name == "Beta")
    }
}
