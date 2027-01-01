import Foundation
import Shared

public enum ParseResult: Equatable {
    case needMore
    case message(MessageEnvelope)
    case invalid
}

/// Incrementally parses the `[type][length][payload]` envelope stream.
///
/// The parser keeps a single buffer and only removes bytes after a complete
/// message is available. It never uses `removeFirst` (which leaves a non-zero
/// `Data.startIndex` and would make later indexing trap).
public final class MessageEnvelopeParser {
    private var buffer = Data()

    public init() {}

    public func append(_ data: Data) {
        buffer.append(data)
    }

    public func next() -> ParseResult {
        guard buffer.count >= 5 else { return .needMore }

        let header = Array(buffer.prefix(5))
        guard let type = MessageTypeV2(rawValue: header[0]) else { return .invalid }

        let length = UInt32(header[1]) << 24 | UInt32(header[2]) << 16
            | UInt32(header[3]) << 8 | UInt32(header[4])
        guard length <= UInt32(MessageEnvelope.maxPayloadSize) else { return .invalid }

        let total = 5 + Int(length)
        guard buffer.count >= total else { return .needMore }

        let payload = Data(buffer.dropFirst(5).prefix(Int(length)))
        buffer.removeSubrange(0..<total)
        return .message(MessageEnvelope(type: type, payload: payload))
    }
}