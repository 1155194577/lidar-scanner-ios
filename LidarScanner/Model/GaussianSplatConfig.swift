import Foundation

enum GaussianSplatPreset: String, CaseIterable, Identifiable, Sendable {
    case safe
    case balanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .safe: return "Safe"
        case .balanced: return "Balanced"
        }
    }

    var description: String {
        switch self {
        case .safe: return "Uses fewer frames and splats to limit memory use and heat."
        case .balanced: return "Uses more frames and splats for detail, with higher memory use and heat."
        }
    }
}

enum GaussianSplatMemoryTier: Equatable, Sendable {
    case unsupported
    case standard
    case high

    init(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        switch physicalMemory {
        case ..<(4 * 1024 * 1024 * 1024): self = .unsupported
        case ..<(7 * 1024 * 1024 * 1024): self = .standard
        default: self = .high
        }
    }
}

struct GaussianSplatConfig: Equatable, Sendable {
    static let splatCeiling: UInt32 = 500_000
    static let resolutionCeiling: UInt32 = 1024
    static let cacheCeiling: UInt64 = 384 * 1024 * 1024
    static let shDegreeCeiling: UInt32 = 2

    let totalTrainSteps: UInt32
    let refineEvery: UInt32
    let maxSplats: UInt32
    let maxResolution: UInt32
    let maxFrames: UInt32
    let maxSceneBatchCacheBytes: UInt64
    let shDegree: UInt32
    let exportEvery: UInt32

    init(totalTrainSteps: UInt32, refineEvery: UInt32, maxSplats: UInt32, maxResolution: UInt32,
         maxFrames: UInt32, maxSceneBatchCacheBytes: UInt64, shDegree: UInt32, exportEvery: UInt32) {
        self.totalTrainSteps = max(1, totalTrainSteps)
        self.refineEvery = max(1, refineEvery)
        // Brush starts with 10,000 random splats when no seed cloud is available.
        self.maxSplats = min(max(10_000, maxSplats), Self.splatCeiling)
        self.maxResolution = min(max(1, maxResolution), Self.resolutionCeiling)
        self.maxFrames = max(1, maxFrames)
        self.maxSceneBatchCacheBytes = min(maxSceneBatchCacheBytes, Self.cacheCeiling)
        self.shDegree = min(shDegree, Self.shDegreeCeiling)
        self.exportEvery = max(1, exportEvery)
    }

    static func recommended(preset: GaussianSplatPreset,
                            physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Self? {
        let limits: (steps: UInt32, splats: UInt32, resolution: UInt32, frames: UInt32, cacheMiB: UInt64, sh: UInt32)
        switch (GaussianSplatMemoryTier(physicalMemory: physicalMemory), preset) {
        case (.unsupported, _): return nil
        case (.standard, .safe): limits = (500, 32_000, 384, 24, 24, 0)
        case (.standard, .balanced): limits = (900, 60_000, 512, 40, 48, 1)
        case (.high, .safe): limits = (750, 55_000, 512, 36, 48, 0)
        case (.high, .balanced): limits = (1_500, 100_000, 640, 60, 96, 1)
        }
        return Self(totalTrainSteps: limits.steps, refineEvery: 50, maxSplats: limits.splats,
                    maxResolution: limits.resolution, maxFrames: limits.frames,
                    maxSceneBatchCacheBytes: limits.cacheMiB * 1024 * 1024, shDegree: limits.sh,
                    exportEvery: limits.steps)
    }
}
