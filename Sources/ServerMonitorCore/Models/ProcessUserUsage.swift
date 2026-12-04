public struct ProcessUserUsage: Identifiable, Sendable {
    public let user: String
    public private(set) var processCount = 0
    public private(set) var cpuPercent: Double?
    public private(set) var isCPUIncomplete = false
    public private(set) var residentMemoryBytes: UInt64 = 0
    public private(set) var isGPUMemoryIncomplete = false
    private var gpuDataAvailable = false
    private var reportedGPUMemoryBytes: UInt64?

    public var id: String { user }
    public var gpuMemoryBytes: UInt64? {
        reportedGPUMemoryBytes ?? (gpuDataAvailable && !isGPUMemoryIncomplete ? 0 : nil)
    }

    private init(user: String) {
        self.user = user
    }

    public static func summarize(
        _ processes: [ServerProcess],
        gpuDataAvailable: Bool,
        gpuIndex: Int?
    ) -> [ProcessUserUsage] {
        var usageByUser: [String: ProcessUserUsage] = [:]
        for process in processes {
            let devices = gpuIndex.map { index in process.gpus.filter { $0.index == index } } ?? process.gpus
            if gpuIndex != nil && devices.isEmpty { continue }
            usageByUser[process.user, default: ProcessUserUsage(user: process.user)]
                .record(process, devices: gpuDataAvailable ? devices : nil)
        }
        return Array(usageByUser.values)
    }

    private mutating func record(_ process: ServerProcess, devices: [ProcessGPUUsage]?) {
        processCount += 1
        if let cpu = process.cpuPercent {
            cpuPercent = (cpuPercent ?? 0) + cpu
        } else {
            isCPUIncomplete = true
        }
        residentMemoryBytes = Self.addBytes(residentMemoryBytes, process.residentMemoryBytes)

        guard let devices else { return }
        gpuDataAvailable = true
        for device in devices {
            if let bytes = device.memoryBytes {
                reportedGPUMemoryBytes = Self.addBytes(reportedGPUMemoryBytes ?? 0, bytes)
            } else {
                isGPUMemoryIncomplete = true
            }
        }
    }

    private static func addBytes(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? UInt64.max : sum
    }
}
