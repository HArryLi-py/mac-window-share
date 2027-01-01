import Foundation
import Combine

/// User settings persisted to `UserDefaults`. Values are clamped on write and
/// on load so a corrupted defaults domain cannot produce invalid media params.
@MainActor
public final class SettingsStore: ObservableObject {

    private enum Keys: String {
        case resolutionScale
        case fps
        case bitrateMbps
        case autoQuality
        case autoReconnect
        case peerSide
        case sensitivity
        case showRemoteCursor
        case edgeTakeover
        case autoPeerSide
    }

    private let defaults: UserDefaults

    @Published public var resolutionScale: Double {
        didSet {
            let clamped = min(max(resolutionScale, 0.5), 1.0)
            if clamped != resolutionScale { resolutionScale = clamped; return }
            defaults.set(clamped, forKey: Keys.resolutionScale.rawValue)
        }
    }

    @Published public var fps: Int {
        didSet {
            let clamped = min(max(fps, 30), 60)
            if clamped != fps { fps = clamped; return }
            defaults.set(clamped, forKey: Keys.fps.rawValue)
        }
    }

    @Published public var bitrateMbps: Int {
        didSet {
            let clamped = min(max(bitrateMbps, 4), 20)
            if clamped != bitrateMbps { bitrateMbps = clamped; return }
            defaults.set(clamped, forKey: Keys.bitrateMbps.rawValue)
        }
    }

    @Published public var autoQuality: Bool {
        didSet { defaults.set(autoQuality, forKey: Keys.autoQuality.rawValue) }
    }

    @Published public var autoReconnect: Bool {
        didSet { defaults.set(autoReconnect, forKey: Keys.autoReconnect.rawValue) }
    }

    @Published public var peerSide: PeerSide {
        didSet { defaults.set(Int(peerSide.rawValue), forKey: Keys.peerSide.rawValue) }
    }

    @Published public var sensitivity: Double {
        didSet {
            let clamped = min(max(sensitivity, 0.5), 2.0)
            if clamped != sensitivity { sensitivity = clamped; return }
            defaults.set(clamped, forKey: Keys.sensitivity.rawValue)
        }
    }

    @Published public var showRemoteCursor: Bool {
        didSet { defaults.set(showRemoteCursor, forKey: Keys.showRemoteCursor.rawValue) }
    }

    /// Move the cursor to the takeover edge to start controlling the peer.
    @Published public var edgeTakeover: Bool {
        didSet { defaults.set(edgeTakeover, forKey: Keys.edgeTakeover.rawValue) }
    }

    /// Derive the peer side from the role: the host's peer sits on its right,
    /// the joining Mac's peer sits on its left.
    @Published public var autoPeerSide: Bool {
        didSet { defaults.set(autoPeerSide, forKey: Keys.autoPeerSide.rawValue) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let storedResolution = defaults.object(forKey: Keys.resolutionScale.rawValue) as? Double ?? 1.0
        self.resolutionScale = min(max(storedResolution, 0.5), 1.0)

        let storedFPS = defaults.object(forKey: Keys.fps.rawValue) as? Int ?? 30
        self.fps = min(max(storedFPS, 30), 60)

        let storedBitrate = defaults.object(forKey: Keys.bitrateMbps.rawValue) as? Int ?? 10
        self.bitrateMbps = min(max(storedBitrate, 4), 20)

        self.autoQuality = defaults.object(forKey: Keys.autoQuality.rawValue) as? Bool ?? true
        self.autoReconnect = defaults.object(forKey: Keys.autoReconnect.rawValue) as? Bool ?? true

        let storedSide = defaults.object(forKey: Keys.peerSide.rawValue) as? Int
            ?? Int(PeerSide.right.rawValue)
        self.peerSide = PeerSide(rawValue: UInt8(clamping: storedSide)) ?? .right

        let storedSensitivity = defaults.object(forKey: Keys.sensitivity.rawValue) as? Double ?? 1.0
        self.sensitivity = min(max(storedSensitivity, 0.5), 2.0)

        self.showRemoteCursor = defaults.object(forKey: Keys.showRemoteCursor.rawValue) as? Bool ?? true
        self.edgeTakeover = defaults.object(forKey: Keys.edgeTakeover.rawValue) as? Bool ?? true
        self.autoPeerSide = defaults.object(forKey: Keys.autoPeerSide.rawValue) as? Bool ?? true
    }
}