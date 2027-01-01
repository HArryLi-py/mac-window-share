import Foundation
import Network
import Combine

@MainActor
public final class PairingListModel: ObservableObject {

    public struct Peer: Identifiable, Equatable {
        public let endpoint: NWEndpoint
        public let name: String
        public var id: String { endpoint.debugDescription }

        public init(endpoint: NWEndpoint, name: String) {
            self.endpoint = endpoint
            self.name = name
        }
    }

    @Published public private(set) var peers: [Peer] = []

    public init() {}

    public func upsert(endpoint: NWEndpoint, name: String) {
        if let index = peers.firstIndex(where: { $0.endpoint == endpoint }) {
            peers[index] = Peer(endpoint: endpoint, name: name)
        } else {
            peers.append(Peer(endpoint: endpoint, name: name))
        }
    }

    /// Replaces the list with the browser's current result set, dropping peers
    /// that went away.
    public func replace(with peers: [(endpoint: NWEndpoint, name: String)]) {
        self.peers = peers.map { Peer(endpoint: $0.endpoint, name: $0.name) }
    }

    public func clear() {
        peers.removeAll()
    }
}