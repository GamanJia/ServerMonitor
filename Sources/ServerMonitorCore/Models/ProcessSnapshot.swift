import Foundation

public struct ProcessSnapshot: Equatable, Sendable {
    public let collectedAt: Date
    public let processes: [ServerProcess]
    public let isTruncated: Bool
    public let gpuDataAvailable: Bool
}

public struct ServerProcess: Identifiable, Equatable, Sendable {
    public let pid: Int
    public let user: String
    public let name: String
    /// A fully occupied logical CPU is 100%. Newly started processes may have no sample yet.
    public let cpuPercent: Double?
    public let memoryPercent: Double
    public let residentMemoryBytes: UInt64
    public let gpus: [ProcessGPUUsage]
    public let taskName: String?
    public let elapsedSeconds: Double?
    public let stateCode: String?
    /// Clock ticks since boot, combined with the PID to distinguish reused PIDs.
    public let startTimeTicks: UInt64?

    public var id: Int { pid }
}

public struct ProcessGPUUsage: Identifiable, Equatable, Sendable {
    public let index: Int
    public let memoryBytes: UInt64?

    public var id: Int { index }
}
