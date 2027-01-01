import Foundation

// MARK: - MessageType

public enum MessageType: UInt8, Sendable {
    case frame = 0x01
    case input = 0x02
    case hello = 0x03
    case bye = 0x04
    case takeControl = 0x05
    case releaseControl = 0x06
    case resize = 0x07
    case mouseEnter = 0x08
    case mouseExit = 0x09
}

// MARK: - FrameHeader

public struct FrameHeader: Equatable, Sendable {
    public let sequenceNumber: UInt32
    public let timestamp: UInt64
    public let width: UInt16
    public let height: UInt16
    public let dataSize: UInt32

    public init(sequenceNumber: UInt32, timestamp: UInt64, width: UInt16, height: UInt16, dataSize: UInt32) {
        self.sequenceNumber = sequenceNumber
        self.timestamp = timestamp
        self.width = width
        self.height = height
        self.dataSize = dataSize
    }

    public func encode() -> Data {
        var data = Data(capacity: 20)
        data.append(contentsOf: withUnsafeBytes(of: sequenceNumber.bigEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: timestamp.bigEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: width.bigEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: height.bigEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: dataSize.bigEndian) { Array($0) })
        return data
    }

    public static func decode(from data: Data) -> FrameHeader? {
        guard data.count >= 20 else { return nil }

        let bytes = Array(data)

        let sequenceNumber = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        let timestamp = UInt64(bytes[4]) << 56 | UInt64(bytes[5]) << 48 | UInt64(bytes[6]) << 40 | UInt64(bytes[7]) << 32 |
                        UInt64(bytes[8]) << 24 | UInt64(bytes[9]) << 16 | UInt64(bytes[10]) << 8 | UInt64(bytes[11])
        let width = UInt16(bytes[12]) << 8 | UInt16(bytes[13])
        let height = UInt16(bytes[14]) << 8 | UInt16(bytes[15])
        let dataSize = UInt32(bytes[16]) << 24 | UInt32(bytes[17]) << 16 | UInt32(bytes[18]) << 8 | UInt32(bytes[19])

        return FrameHeader(
            sequenceNumber: sequenceNumber,
            timestamp: timestamp,
            width: width,
            height: height,
            dataSize: dataSize
        )
    }
}

// MARK: - MouseButton

public enum MouseButton: UInt8, Equatable, Sendable {
    case left = 0x01
    case right = 0x02
    case middle = 0x03
}

// MARK: - KeyModifiers

public struct KeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let shift = KeyModifiers(rawValue: 1 << 0)
    public static let control = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)
}

// MARK: - InputEvent

public enum InputEvent: Equatable, Sendable {
    case mouse(x: Double, y: Double, button: MouseButton, pressed: Bool)
    /// A move while a button is held down. Sent while dragging so the remote
    /// cursor follows the pointer instead of freezing until mouse-up.
    case mouseDrag(x: Double, y: Double, button: MouseButton)
    case key(keyCode: UInt16, pressed: Bool, modifiers: KeyModifiers)

    public func encode() -> Data {
        var data = Data()

        switch self {
        case .mouse(let x, let y, let button, let pressed):
            data.append(0x01) // mouse event type
            data.append(contentsOf: withUnsafeBytes(of: x.bitPattern.bigEndian) { Array($0) })
            data.append(contentsOf: withUnsafeBytes(of: y.bitPattern.bigEndian) { Array($0) })
            data.append(button.rawValue)
            data.append(pressed ? 1 : 0)

        case .mouseDrag(let x, let y, let button):
            data.append(0x03) // mouse drag event type
            data.append(contentsOf: withUnsafeBytes(of: x.bitPattern.bigEndian) { Array($0) })
            data.append(contentsOf: withUnsafeBytes(of: y.bitPattern.bigEndian) { Array($0) })
            data.append(button.rawValue)

        case .key(let keyCode, let pressed, let modifiers):
            data.append(0x02) // key event type
            data.append(contentsOf: withUnsafeBytes(of: keyCode.bigEndian) { Array($0) })
            data.append(pressed ? 1 : 0)
            data.append(modifiers.rawValue)
        }

        return data
    }

    public static func decode(from data: Data) -> InputEvent? {
        guard !data.isEmpty else { return nil }

        let eventType = data[0]

        switch eventType {
        case 0x01: // mouse
            guard data.count >= 19 else { return nil }

            let bytes = Array(data)
            let xBits = UInt64(bytes[1]) << 56 | UInt64(bytes[2]) << 48 | UInt64(bytes[3]) << 40 | UInt64(bytes[4]) << 32 |
                        UInt64(bytes[5]) << 24 | UInt64(bytes[6]) << 16 | UInt64(bytes[7]) << 8 | UInt64(bytes[8])
            let yBits = UInt64(bytes[9]) << 56 | UInt64(bytes[10]) << 48 | UInt64(bytes[11]) << 40 | UInt64(bytes[12]) << 32 |
                        UInt64(bytes[13]) << 24 | UInt64(bytes[14]) << 16 | UInt64(bytes[15]) << 8 | UInt64(bytes[16])
            let x = Double(bitPattern: xBits)
            let y = Double(bitPattern: yBits)

            guard let button = MouseButton(rawValue: bytes[17]) else { return nil }
            let pressed = bytes[18] != 0

            return .mouse(x: x, y: y, button: button, pressed: pressed)

        case 0x03: // mouse drag
            guard data.count >= 18 else { return nil }

            let bytes = Array(data)
            let xBits = UInt64(bytes[1]) << 56 | UInt64(bytes[2]) << 48 | UInt64(bytes[3]) << 40 | UInt64(bytes[4]) << 32 |
                        UInt64(bytes[5]) << 24 | UInt64(bytes[6]) << 16 | UInt64(bytes[7]) << 8 | UInt64(bytes[8])
            let yBits = UInt64(bytes[9]) << 56 | UInt64(bytes[10]) << 48 | UInt64(bytes[11]) << 40 | UInt64(bytes[12]) << 32 |
                        UInt64(bytes[13]) << 24 | UInt64(bytes[14]) << 16 | UInt64(bytes[15]) << 8 | UInt64(bytes[16])

            guard let button = MouseButton(rawValue: bytes[17]) else { return nil }

            return .mouseDrag(x: Double(bitPattern: xBits), y: Double(bitPattern: yBits), button: button)

        case 0x02: // key
            guard data.count >= 5 else { return nil }

            let bytes = Array(data)
            let keyCode = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
            let pressed = bytes[3] != 0
            let modifiers = KeyModifiers(rawValue: bytes[4])

            return .key(keyCode: keyCode, pressed: pressed, modifiers: modifiers)

        default:
            return nil
        }
    }
}

// MARK: - ResizeMessage

public struct ResizeMessage: Equatable, Sendable {
    public let width: CGFloat
    public let height: CGFloat

    public init(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }

    public func encode() -> Data {
        var data = Data(capacity: 16)
        data.append(contentsOf: withUnsafeBytes(of: Double(width).bitPattern.bigEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: Double(height).bitPattern.bigEndian) { Array($0) })
        return data
    }

    public static func decode(from data: Data) -> ResizeMessage? {
        guard data.count >= 16 else { return nil }

        let bytes = Array(data)
        let widthBits = UInt64(bytes[0]) << 56 | UInt64(bytes[1]) << 48 | UInt64(bytes[2]) << 40 | UInt64(bytes[3]) << 32 |
                        UInt64(bytes[4]) << 24 | UInt64(bytes[5]) << 16 | UInt64(bytes[6]) << 8 | UInt64(bytes[7])
        let heightBits = UInt64(bytes[8]) << 56 | UInt64(bytes[9]) << 48 | UInt64(bytes[10]) << 40 | UInt64(bytes[11]) << 32 |
                         UInt64(bytes[12]) << 24 | UInt64(bytes[13]) << 16 | UInt64(bytes[14]) << 8 | UInt64(bytes[15])

        let width = CGFloat(Double(bitPattern: widthBits))
        let height = CGFloat(Double(bitPattern: heightBits))

        return ResizeMessage(width: width, height: height)
    }
}

// MARK: - CrossingMessage

/// Payload for `.mouseEnter` and `.mouseExit` messages.
/// Carries the normalized Y position (0.0–1.0, top-left origin) where the cursor
/// should appear on the receiving side.
public struct CrossingMessage: Equatable, Sendable {
    public let normalizedY: Double

    public init(normalizedY: Double) {
        self.normalizedY = normalizedY
    }

    public func encode() -> Data {
        var data = Data(capacity: 8)
        data.append(contentsOf: withUnsafeBytes(of: normalizedY.bitPattern.bigEndian) { Array($0) })
        return data
    }

    public static func decode(from data: Data) -> CrossingMessage? {
        guard data.count >= 8 else { return nil }

        let bytes = Array(data)
        let yBits = UInt64(bytes[0]) << 56 | UInt64(bytes[1]) << 48 | UInt64(bytes[2]) << 40 | UInt64(bytes[3]) << 32 |
                     UInt64(bytes[4]) << 24 | UInt64(bytes[5]) << 16 | UInt64(bytes[6]) << 8 | UInt64(bytes[7])

        let y = Double(bitPattern: yBits)
        return CrossingMessage(normalizedY: y)
    }
}
