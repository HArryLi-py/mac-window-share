import Foundation

/// Chooses bitrate / frame rate from the outgoing queue depth.
public struct AdaptiveQualityController {

    public private(set) var recommendedBitrate: Int
    public private(set) var recommendedFPS: Int
    public private(set) var shouldRequestKeyframe = false

    private let minBitrate = 4_000_000
    private let maxBitrate = 20_000_000
    private let maxFPS: Int
    private let evaluationInterval = 10
    private let sampleWindow = 30
    private var depthSamples: [Int] = []

    public init(initialBitrate: Int, maxFPS: Int = 30) {
        recommendedBitrate = min(max(initialBitrate, minBitrate), maxBitrate)
        self.maxFPS = max(15, maxFPS)
        recommendedFPS = self.maxFPS
    }

    public mutating func record(queueDepth: Int) {
        depthSamples.append(queueDepth)
        if depthSamples.count > sampleWindow {
            depthSamples.removeFirst(depthSamples.count - sampleWindow)
        }
        guard depthSamples.count % evaluationInterval == 0 else { return }

        let average = Double(depthSamples.reduce(0, +)) / Double(depthSamples.count)

        if average > 8 {
            if recommendedBitrate > minBitrate {
                recommendedBitrate = max(Int(Double(recommendedBitrate) * 0.75), minBitrate)
            } else if recommendedFPS > 15 {
                recommendedFPS = recommendedFPS > 24 ? 24 : 15
            }
        } else if average < 2 {
            if recommendedFPS < maxFPS {
                // Step back up: 15 → 24 → 30 → the user's configured maximum.
                switch recommendedFPS {
                case 15: recommendedFPS = 24
                case 24: recommendedFPS = 30
                default: recommendedFPS = maxFPS
                }
            } else if recommendedBitrate < maxBitrate {
                recommendedBitrate = min(Int(Double(recommendedBitrate) * 1.25), maxBitrate)
            }
        }
    }

    public mutating func recordDecodeFailure() {
        shouldRequestKeyframe = true
    }

    public mutating func clearKeyframeRequest() {
        shouldRequestKeyframe = false
    }
}