import Foundation

public struct CPUJiffies: Equatable, Sendable {
    public let total: UInt64
    public let idle: UInt64

    public init(total: UInt64, idle: UInt64) {
        self.total = total
        self.idle = idle
    }

    public func usagePercent(since previous: CPUJiffies) -> Double? {
        guard total > previous.total, idle >= previous.idle else { return nil }
        let deltaTotal = total - previous.total
        let deltaIdle = idle - previous.idle
        guard deltaTotal > 0 else { return nil }
        let busy = deltaTotal > deltaIdle ? (deltaTotal - deltaIdle) : 0
        return min(100.0, max(0.0, (Double(busy) / Double(deltaTotal)) * 100.0))
    }
}

public struct CPUMetrics: Equatable, Sendable {
    public let usagePercent: Double?
    public let cores: Int
    public let load1: Double
    public let load5: Double
    public let load15: Double
    public let rawJiffies: CPUJiffies?

    public init(
        usagePercent: Double?,
        cores: Int,
        load1: Double,
        load5: Double,
        load15: Double,
        rawJiffies: CPUJiffies?
    ) {
        self.usagePercent = usagePercent
        self.cores = cores
        self.load1 = load1
        self.load5 = load5
        self.load15 = load15
        self.rawJiffies = rawJiffies
    }
}

public struct MemoryMetrics: Equatable, Sendable {
    public let totalBytes: UInt64
    public let availableBytes: UInt64
    public let freeBytes: UInt64
    public let buffersBytes: UInt64
    public let cachedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let swapFreeBytes: UInt64

    public var usedBytes: UInt64 {
        totalBytes > availableBytes ? (totalBytes - availableBytes) : 0
    }

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return (Double(usedBytes) / Double(totalBytes)) * 100.0
    }

    public var swapUsedBytes: UInt64 {
        swapTotalBytes > swapFreeBytes ? (swapTotalBytes - swapFreeBytes) : 0
    }

    public var swapUsedPercent: Double {
        guard swapTotalBytes > 0 else { return 0 }
        return (Double(swapUsedBytes) / Double(swapTotalBytes)) * 100.0
    }

    public init(
        totalBytes: UInt64,
        availableBytes: UInt64,
        freeBytes: UInt64,
        buffersBytes: UInt64,
        cachedBytes: UInt64,
        swapTotalBytes: UInt64,
        swapFreeBytes: UInt64
    ) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.freeBytes = freeBytes
        self.buffersBytes = buffersBytes
        self.cachedBytes = cachedBytes
        self.swapTotalBytes = swapTotalBytes
        self.swapFreeBytes = swapFreeBytes
    }
}

public struct GPUProcessInfo: Identifiable, Equatable, Sendable {
    public var id: String { "\(gpuUUID)-\(pid)" }
    public let gpuUUID: String
    public let pid: Int
    public let user: String
    public let usedMemoryMiB: Double
    public let commandName: String
    public let fullCommand: String

    public init(
        gpuUUID: String,
        pid: Int,
        user: String,
        usedMemoryMiB: Double,
        commandName: String,
        fullCommand: String
    ) {
        self.gpuUUID = gpuUUID
        self.pid = pid
        self.user = user
        self.usedMemoryMiB = usedMemoryMiB
        self.commandName = commandName
        self.fullCommand = fullCommand
    }
}

public struct GPUMetrics: Identifiable, Equatable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let uuid: String
    public let name: String
    public let utilizationPercent: Double?
    public let memoryControllerPercent: Double?
    public let memoryUsedMiB: Double
    public let memoryTotalMiB: Double
    public let temperatureC: Double?
    public let powerDrawW: Double?
    public let powerLimitW: Double?
    public let processes: [GPUProcessInfo]

    public var memoryFreeMiB: Double {
        max(0, memoryTotalMiB - memoryUsedMiB)
    }

    public var memoryUsedPercent: Double {
        guard memoryTotalMiB > 0 else { return 0 }
        return min(100.0, max(0.0, (memoryUsedMiB / memoryTotalMiB) * 100.0))
    }

    /// Considers a GPU "free / idle" when <10% VRAM is allocated and <15% compute utilization.
    public var isFree: Bool {
        memoryUsedPercent < 10.0 && (utilizationPercent ?? 0) < 15.0
    }

    public var shortName: String {
        name.replacingOccurrences(of: "NVIDIA ", with: "")
            .replacingOccurrences(of: "GeForce ", with: "")
    }

    public init(
        index: Int,
        uuid: String,
        name: String,
        utilizationPercent: Double?,
        memoryControllerPercent: Double?,
        memoryUsedMiB: Double,
        memoryTotalMiB: Double,
        temperatureC: Double?,
        powerDrawW: Double?,
        powerLimitW: Double?,
        processes: [GPUProcessInfo]
    ) {
        self.index = index
        self.uuid = uuid
        self.name = name
        self.utilizationPercent = utilizationPercent
        self.memoryControllerPercent = memoryControllerPercent
        self.memoryUsedMiB = memoryUsedMiB
        self.memoryTotalMiB = memoryTotalMiB
        self.temperatureC = temperatureC
        self.powerDrawW = powerDrawW
        self.powerLimitW = powerLimitW
        self.processes = processes
    }
}

public struct DiskMetrics: Identifiable, Equatable, Sendable {
    public var id: String { mountPoint }
    public let filesystem: String
    public let mountPoint: String
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let availableBytes: UInt64
    public let reportedPercent: Double?

    public var usedPercent: Double {
        if let p = reportedPercent { return p }
        guard totalBytes > 0 else { return 0 }
        return (Double(usedBytes) / Double(totalBytes)) * 100.0
    }

    public var freePercent: Double {
        max(0, 100.0 - usedPercent)
    }

    public var isSystemPartition: Bool {
        mountPoint.hasPrefix("/boot") ||
        mountPoint.hasPrefix("/snap/") ||
        mountPoint.hasPrefix("/run/") ||
        mountPoint.hasPrefix("/sys/") ||
        mountPoint.hasPrefix("/proc/")
    }

    public var isWarning: Bool {
        usedPercent >= 80.0 && usedPercent < 90.0
    }

    public var isCritical: Bool {
        usedPercent >= 90.0
    }

    public init(
        filesystem: String,
        mountPoint: String,
        totalBytes: UInt64,
        usedBytes: UInt64,
        availableBytes: UInt64,
        reportedPercent: Double?
    ) {
        self.filesystem = filesystem
        self.mountPoint = mountPoint
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
        self.reportedPercent = reportedPercent
    }
}

public struct ServerSnapshot: Equatable, Sendable {
    public let hostname: String
    public let uptimeSeconds: Double
    public let cpu: CPUMetrics
    public let memory: MemoryMetrics
    public let gpus: [GPUMetrics]
    public let disks: [DiskMetrics]
    public let collectedAt: Date
    public let latencyMs: Int

    public var visibleDisks: [DiskMetrics] {
        disks.filter { !$0.isSystemPartition }
    }

    public init(
        hostname: String,
        uptimeSeconds: Double,
        cpu: CPUMetrics,
        memory: MemoryMetrics,
        gpus: [GPUMetrics],
        disks: [DiskMetrics],
        collectedAt: Date,
        latencyMs: Int
    ) {
        self.hostname = hostname
        self.uptimeSeconds = uptimeSeconds
        self.cpu = cpu
        self.memory = memory
        self.gpus = gpus
        self.disks = disks
        self.collectedAt = collectedAt
        self.latencyMs = latencyMs
    }
}

public enum ConnectionStatus: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case reconnecting(attempt: Int, error: String)
    case offline(error: String)
    case paused

    public var label: String {
        switch self {
        case .idle: return "待机"
        case .connecting: return "连接中"
        case .connected: return "在线"
        case .reconnecting(let attempt, _): return "重连中(\(attempt))"
        case .offline: return "离线"
        case .paused: return "已暂停"
        }
    }

    public var isOnline: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// Fixed-capacity ring buffer for ultra-low memory history charts (default 60 points).
public struct MetricRingBuffer: Equatable, Sendable {
    public let capacity: Int
    public private(set) var values: [Double] = []

    public init(capacity: Int = 60) {
        self.capacity = capacity
        self.values.reserveCapacity(capacity)
    }

    public mutating func append(_ value: Double) {
        if values.count >= capacity {
            values.removeFirst(values.count - capacity + 1)
        }
        values.append(value)
    }
}

public struct ServerRuntimeState: Identifiable, Sendable {
    public var id: String { config.id }
    public var config: ServerConfig
    public var status: ConnectionStatus = .idle
    public var snapshot: ServerSnapshot?
    public var cpuHistory = MetricRingBuffer(capacity: 60)
    public var memoryHistory = MetricRingBuffer(capacity: 60)
    public var gpuUtilHistory: [Int: MetricRingBuffer] = [:]
    public var lastError: String?

    public init(config: ServerConfig) {
        self.config = config
    }

    public mutating func record(_ snap: ServerSnapshot) {
        self.snapshot = snap
        self.status = .connected
        self.lastError = nil
        if let cpuPct = snap.cpu.usagePercent {
            cpuHistory.append(cpuPct)
        }
        memoryHistory.append(snap.memory.usedPercent)
        for gpu in snap.gpus {
            var buf = gpuUtilHistory[gpu.index] ?? MetricRingBuffer(capacity: 60)
            buf.append(gpu.utilizationPercent ?? gpu.memoryUsedPercent)
            gpuUtilHistory[gpu.index] = buf
        }
    }
}

public enum Formatters {
    public static func bytes(_ bytes: UInt64) -> String {
        let tb = 1_099_511_627_776.0 // 1 TiB
        let gb = 1_073_741_824.0     // 1 GiB
        let mb = 1_048_576.0         // 1 MiB
        let val = Double(bytes)
        if val >= tb {
            return String(format: "%.2f TB", val / tb)
        } else if val >= gb {
            if val >= 100 * gb {
                return String(format: "%.0f GB", val / gb)
            }
            return String(format: "%.1f GB", val / gb)
        } else if val >= mb {
            return String(format: "%.0f MB", val / mb)
        } else {
            return String(format: "%.0f KB", val / 1024.0)
        }
    }

    public static func mib(_ mib: Double) -> String {
        if mib >= 1024.0 {
            return String(format: "%.1f GB", mib / 1024.0)
        }
        return String(format: "%.0f MB", mib)
    }

    public static func uptime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        if days > 0 {
            return "\(days)天\(hours)时"
        } else if hours > 0 {
            return "\(hours)时\(mins)分"
        } else {
            return "\(mins)分"
        }
    }
}
