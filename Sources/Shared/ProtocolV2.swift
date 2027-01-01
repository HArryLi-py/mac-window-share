import Foundation

// MARK: - Message Types (v2)

public enum MessageTypeV2: UInt8, Sendable {
    case videoSample = 0x01
    case input = 0x02
    case mouseDelta = 0x03
    case hello = 0x04
    case takeControl = 0x05
    case releaseControl = 0x06
    case videoConfig = 0x07
    case stats = 0x08
    case bye = 0x09
    case scroll = 0x0A
    case rejectControl = 0x0B
    case requestKeyframe = 0x0C
    case ping = 0x0D
    case pong = 0x0E
    case transfer = 0x0F
    case controlPermission = 0x10
    case sharingMode = 0x11
    case windowCollaboration = 0x12
}

public enum PeerSide: UInt8, Sendable {
    case left = 0
    case right = 1
}

// MARK: - Envelope

/// Every message on the wire is `[type: u8][payloadLength: u32][payload]`.
public struct MessageEnvelope: Equatable, Sendable {
    public static let maxPayloadSize = 8 * 1024 * 1024

    public let type: MessageTypeV2
    public let payload: Data

    public init(type: MessageTypeV2, payload: Data) {
        self.type = type
        self.payload = payload
    }

    public func encode() -> Data {
        var data = Data(capacity: 5 + payload.count)
        data.append(type.rawValue)
        data.appendBigEndian(UInt32(payload.count))
        data.append(payload)
        return data
    }

    public static func decode(from data: Data) -> MessageEnvelope? {
        guard data.count >= 5 else { return nil }
        let bytes = Array(data.prefix(5))
        guard let type = MessageTypeV2(rawValue: bytes[0]) else { return nil }
        let length = UInt32(bytes[1]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 8 | UInt32(bytes[4])
        guard length <= UInt32(maxPayloadSize), data.count >= 5 + Int(length) else { return nil }
        let payload = Data(data.dropFirst(5).prefix(Int(length)))
        return MessageEnvelope(type: type, payload: payload)
    }
}

// MARK: - Hello

public struct HelloMessage: Equatable, Sendable {
    public static let currentProtocolVersion: UInt16 = 2

    public static func isCompatible(version: UInt16) -> Bool {
        version == currentProtocolVersion
    }

    public let protocolVersion: UInt16
    public let deviceName: String
    public let screenWidth: UInt16
    public let screenHeight: UInt16
    public let peerSide: PeerSide
    public let supportsWindowCollaboration: Bool

    public init(protocolVersion: UInt16, deviceName: String,
                screenWidth: UInt16, screenHeight: UInt16, peerSide: PeerSide,
                supportsWindowCollaboration: Bool = false) {
        self.protocolVersion = protocolVersion
        self.deviceName = deviceName
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.peerSide = peerSide
        self.supportsWindowCollaboration = supportsWindowCollaboration
    }

    public func encode() -> Data {
        var data = Data()
        data.appendBigEndian(protocolVersion)
        let nameBytes = Array(deviceName.utf8)
        data.appendBigEndian(UInt16(clamping: nameBytes.count))
        data.append(contentsOf: nameBytes)
        data.appendBigEndian(screenWidth)
        data.appendBigEndian(screenHeight)
        data.append(peerSide.rawValue)
        if supportsWindowCollaboration { data.append(1) }
        return data
    }

    public static func decode(from data: Data) -> HelloMessage? {
        let bytes = Array(data)
        guard bytes.count >= 7 else { return nil }
        let version = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        let nameLength = Int(UInt16(bytes[2]) << 8 | UInt16(bytes[3]))
        var index = 4
        guard bytes.count >= index + nameLength + 5 else { return nil }
        let name = String(decoding: bytes[index..<(index + nameLength)], as: UTF8.self)
        index += nameLength
        let width = UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
        index += 2
        let height = UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
        index += 2
        guard let side = PeerSide(rawValue: bytes[index]) else { return nil }
        return HelloMessage(protocolVersion: version, deviceName: name,
                            screenWidth: width, screenHeight: height, peerSide: side,
                            supportsWindowCollaboration: index + 1 < bytes.count && bytes[index + 1] == 1)
    }
}

// MARK: - Control Messages

public struct TakeControlMessage: Equatable, Sendable {
    public let edge: PeerSide
    public let normalizedY: Double

    public init(edge: PeerSide, normalizedY: Double) {
        self.edge = edge
        self.normalizedY = normalizedY
    }

    public func encode() -> Data {
        var data = Data()
        data.append(edge.rawValue)
        data.appendBigEndian(normalizedY)
        return data
    }

    public static func decode(from data: Data) -> TakeControlMessage? {
        let bytes = Array(data)
        guard bytes.count >= 9, let edge = PeerSide(rawValue: bytes[0]) else { return nil }
        let yBits = bytes[1..<9].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return TakeControlMessage(edge: edge, normalizedY: Double(bitPattern: yBits))
    }
}

public struct ReleaseControlMessage: Equatable, Sendable {
    public let reason: UInt8

    public let normalizedY: Double?

    public init(reason: UInt8, normalizedY: Double? = nil) {
        self.reason = reason
        self.normalizedY = normalizedY.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
    }

    public func encode() -> Data {
        var result = Data([reason])
        if let normalizedY { result.append(CrossingMessage(normalizedY: normalizedY).encode()) }
        return result
    }

    public static func decode(from data: Data) -> ReleaseControlMessage? {
        guard let first = data.first else { return nil }
        if data.count == 1 { return ReleaseControlMessage(reason: first) }
        guard data.count == 9, let y = CrossingMessage.decode(from: Data(data.dropFirst()))?.normalizedY,
              y.isFinite else { return nil }
        return ReleaseControlMessage(reason: first, normalizedY: y)
    }
}

public struct RejectControlMessage: Equatable, Sendable {
    public let reason: UInt8

    public init(reason: UInt8) { self.reason = reason }

    public func encode() -> Data { Data([reason]) }

    public static func decode(from data: Data) -> RejectControlMessage? {
        guard let first = data.first else { return nil }
        return RejectControlMessage(reason: first)
    }
}

// MARK: - Video

public struct VideoConfigMessage: Equatable, Sendable {
    public let sps: Data
    public let pps: Data

    public init(sps: Data, pps: Data) {
        self.sps = sps
        self.pps = pps
    }

    public func encode() -> Data {
        var data = Data(capacity: 8 + sps.count + pps.count)
        data.appendBigEndian(UInt32(sps.count))
        data.append(sps)
        data.appendBigEndian(UInt32(pps.count))
        data.append(pps)
        return data
    }

    public static func decode(from data: Data) -> VideoConfigMessage? {
        let bytes = Array(data)
        guard bytes.count >= 8 else { return nil }
        let spsLength = Int(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        var index = 4
        guard bytes.count >= index + spsLength + 4 else { return nil }
        let sps = Data(bytes[index..<(index + spsLength)])
        index += spsLength
        let ppsLength = Int(UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16 | UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3]))
        index += 4
        guard bytes.count >= index + ppsLength else { return nil }
        let pps = Data(bytes[index..<(index + ppsLength)])
        return VideoConfigMessage(sps: sps, pps: pps)
    }
}

public struct VideoSampleHeader: Equatable, Sendable {
    public let isKeyframe: Bool
    public let ptsMicros: UInt64
    public let width: UInt16
    public let height: UInt16

    public init(isKeyframe: Bool, ptsMicros: UInt64, width: UInt16, height: UInt16) {
        self.isKeyframe = isKeyframe
        self.ptsMicros = ptsMicros
        self.width = width
        self.height = height
    }

    public func encode() -> Data {
        var data = Data()
        data.append(isKeyframe ? 1 : 0)
        data.appendBigEndian(ptsMicros)
        data.appendBigEndian(width)
        data.appendBigEndian(height)
        return data
    }

    public static func decode(from data: Data) -> VideoSampleHeader? {
        let bytes = Array(data)
        guard bytes.count >= 13 else { return nil }
        let pts = bytes[1..<9].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let width = UInt16(bytes[9]) << 8 | UInt16(bytes[10])
        let height = UInt16(bytes[11]) << 8 | UInt16(bytes[12])
        return VideoSampleHeader(isKeyframe: bytes[0] != 0, ptsMicros: pts, width: width, height: height)
    }
}

// MARK: - Input

public struct MouseDeltaMessage: Equatable, Sendable {
    public let dx: Double
    public let dy: Double

    public init(dx: Double, dy: Double) {
        self.dx = dx
        self.dy = dy
    }

    public func encode() -> Data {
        var data = Data()
        data.appendBigEndian(dx)
        data.appendBigEndian(dy)
        return data
    }

    public static func decode(from data: Data) -> MouseDeltaMessage? {
        let bytes = Array(data)
        guard bytes.count >= 16 else { return nil }
        let dxBits = bytes[0..<8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let dyBits = bytes[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return MouseDeltaMessage(dx: Double(bitPattern: dxBits), dy: Double(bitPattern: dyBits))
    }
}

public struct ScrollMessage: Equatable, Sendable {
    public let dx: Double
    public let dy: Double
    public let phase: UInt8

    public init(dx: Double, dy: Double, phase: UInt8) {
        self.dx = dx
        self.dy = dy
        self.phase = phase
    }

    public func encode() -> Data {
        var data = Data()
        data.appendBigEndian(dx)
        data.appendBigEndian(dy)
        data.append(phase)
        return data
    }

    public static func decode(from data: Data) -> ScrollMessage? {
        let bytes = Array(data)
        guard bytes.count >= 17 else { return nil }
        let dxBits = bytes[0..<8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let dyBits = bytes[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return ScrollMessage(dx: Double(bitPattern: dxBits), dy: Double(bitPattern: dyBits), phase: bytes[16])
    }
}

// MARK: - Ping / Pong

public struct PingMessage: Equatable, Sendable {
    public let sentMicros: UInt64

    public init(sentMicros: UInt64) {
        self.sentMicros = sentMicros
    }

    public func encode() -> Data {
        var data = Data(capacity: 8)
        data.appendBigEndian(sentMicros)
        return data
    }

    public static func decode(from data: Data) -> PingMessage? {
        let bytes = Array(data)
        guard bytes.count >= 8 else { return nil }
        let micros = bytes[0..<8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return PingMessage(sentMicros: micros)
    }
}

// MARK: - Stats

public struct StatsMessage: Equatable, Sendable {
    public let fps: UInt16
    public let bitrateKbps: UInt32
    public let latencyMs: UInt16

    public init(fps: UInt16, bitrateKbps: UInt32, latencyMs: UInt16) {
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.latencyMs = latencyMs
    }

    public func encode() -> Data {
        var data = Data()
        data.appendBigEndian(fps)
        data.appendBigEndian(bitrateKbps)
        data.appendBigEndian(latencyMs)
        return data
    }

    public static func decode(from data: Data) -> StatsMessage? {
        let bytes = Array(data)
        guard bytes.count >= 8 else { return nil }
        let fps = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        let bitrate = UInt32(bytes[2]) << 24 | UInt32(bytes[3]) << 16 | UInt32(bytes[4]) << 8 | UInt32(bytes[5])
        let latency = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        return StatsMessage(fps: fps, bitrateKbps: bitrate, latencyMs: latency)
    }
}

// MARK: - Big-endian helpers

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        append(contentsOf: Swift.withUnsafeBytes(of: value.bigEndian) { Array($0) })
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(contentsOf: Swift.withUnsafeBytes(of: value.bigEndian) { Array($0) })
    }

    mutating func appendBigEndian(_ value: UInt64) {
        append(contentsOf: Swift.withUnsafeBytes(of: value.bigEndian) { Array($0) })
    }

    mutating func appendBigEndian(_ value: Double) {
        append(contentsOf: Swift.withUnsafeBytes(of: value.bitPattern.bigEndian) { Array($0) })
    }
}