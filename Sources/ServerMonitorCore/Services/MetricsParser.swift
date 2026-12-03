import Foundation

public enum MetricsParser {
    public static let beginMarker = "<<<SM_BEGIN>>>"
    public static let gpuMarker = "<<<SM_GPU>>>"
    public static let gprocMarker = "<<<SM_GPROC>>>"
    public static let puserMarker = "<<<SM_PUSER>>>"
    public static let diskMarker = "<<<SM_DISK>>>"
    public static let endMarker = "<<<SM_END>>>"

    private enum Section {
        case header
        case gpu
        case gproc
        case puser
        case disk
    }

    public static func parse(
        frameLines: [String],
        previousCPU: CPUJiffies?,
        latencyMs: Int,
        collectedAt: Date = Date()
    ) -> ServerSnapshot? {
        var section: Section = .header

        var hostname = "unknown"
        var cpuStat0: CPUJiffies?
        var cpuStat: CPUJiffies?
        var load1 = 0.0
        var load5 = 0.0
        var load15 = 0.0
        var uptimeSeconds = 0.0
        var nproc = 1
        var memKV: [String: UInt64] = [:]

        var rawGPUs: [(
            index: Int,
            uuid: String,
            name: String,
            util: Double?,
            memUtil: Double?,
            memUsed: Double,
            memTotal: Double,
            temp: Double?,
            powerDraw: Double?,
            powerLimit: Double?
        )] = []

        var rawGProcs: [(gpuUUID: String, pid: Int, usedMiB: Double, command: String)] = []
        var pidUsers: [Int: String] = [:]
        var disks: [DiskMetrics] = []
        var seenMounts = Set<String>()

        for rawLine in frameLines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line == beginMarker || line == endMarker {
                continue
            }
            switch line {
            case gpuMarker:
                section = .gpu
                continue
            case gprocMarker:
                section = .gproc
                continue
            case puserMarker:
                section = .puser
                continue
            case diskMarker:
                section = .disk
                continue
            default:
                break
            }

            switch section {
            case .header:
                if line.hasPrefix("HOST:") {
                    let val = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if !val.isEmpty { hostname = val }
                } else if line.hasPrefix("CPUSTAT0:") {
                    cpuStat0 = parseCPUStat(String(line.dropFirst(9)))
                } else if line.hasPrefix("CPUSTAT:") {
                    cpuStat = parseCPUStat(String(line.dropFirst(8)))
                } else if line.hasPrefix("LOAD:") {
                    let parts = line.dropFirst(5).split(whereSeparator: { $0.isWhitespace })
                    if parts.count >= 3 {
                        load1 = Double(parts[0]) ?? 0
                        load5 = Double(parts[1]) ?? 0
                        load15 = Double(parts[2]) ?? 0
                    }
                } else if line.hasPrefix("UPTIME:") {
                    let parts = line.dropFirst(7).split(whereSeparator: { $0.isWhitespace })
                    if let first = parts.first, let val = Double(first) {
                        uptimeSeconds = val
                    }
                } else if line.hasPrefix("NPROC:") {
                    let val = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    if let n = Int(val), n > 0 { nproc = n }
                } else if line.hasPrefix("MEM:") {
                    let parts = line.dropFirst(4).split(whereSeparator: { $0.isWhitespace })
                    if parts.count >= 2, let kb = UInt64(parts[1]) {
                        memKV[String(parts[0])] = kb * 1024
                    }
                }

            case .gpu:
                let cols = line.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard cols.count >= 10, let idx = Int(cols[0]) else { continue }
                let uuid = cols[1]
                let name = cols[2]
                let util = parseOptionalDouble(cols[3])
                let memUtil = parseOptionalDouble(cols[4])
                let memUsed = parseOptionalDouble(cols[5]) ?? 0
                let memTotal = parseOptionalDouble(cols[6]) ?? 0
                let temp = parseOptionalDouble(cols[7])
                let powerDraw = parseOptionalDouble(cols[8])
                let powerLimit = parseOptionalDouble(cols[9])
                rawGPUs.append((idx, uuid, name, util, memUtil, memUsed, memTotal, temp, powerDraw, powerLimit))

            case .gproc:
                // gpu_uuid, pid, used_memory, process_name (command may theoretically contain commas)
                let parts = line.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count >= 4, let pid = Int(parts[1]) else { continue }
                let usedMiB = parseOptionalDouble(parts[2]) ?? 0
                rawGProcs.append((parts[0], pid, usedMiB, parts[3]))

            case .puser:
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, let pid = Int(parts[0]) {
                    pidUsers[pid] = String(parts[1])
                }

            case .disk:
                let cols = line.split(separator: "|", maxSplits: 5, omittingEmptySubsequences: false)
                guard cols.count >= 6 else { continue }
                let fs = String(cols[0])
                let total = UInt64(cols[1]) ?? 0
                let used = UInt64(cols[2]) ?? 0
                let avail = UInt64(cols[3]) ?? 0
                let pctStr = cols[4].replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
                let pct = Double(pctStr)
                let mount = String(cols[5])
                guard total > 0, !mount.isEmpty, !seenMounts.contains(mount) else { continue }
                seenMounts.insert(mount)
                disks.append(DiskMetrics(
                    filesystem: fs,
                    mountPoint: mount,
                    totalBytes: total,
                    usedBytes: used,
                    availableBytes: avail,
                    reportedPercent: pct
                ))
            }
        }

        guard memKV["MemTotal"] != nil || cpuStat != nil || !rawGPUs.isEmpty else {
            return nil
        }

        let baselineCPU = cpuStat0 ?? previousCPU
        let cpuUsage: Double?
        if let current = cpuStat, let baseline = baselineCPU {
            cpuUsage = current.usagePercent(since: baseline)
        } else {
            cpuUsage = nil
        }

        let cpu = CPUMetrics(
            usagePercent: cpuUsage,
            cores: nproc,
            load1: load1,
            load5: load5,
            load15: load15,
            rawJiffies: cpuStat
        )

        let memTotal = memKV["MemTotal"] ?? 0
        let memFree = memKV["MemFree"] ?? 0
        let buffers = memKV["Buffers"] ?? 0
        let cached = memKV["Cached"] ?? 0
        let memAvailable = memKV["MemAvailable"] ?? min(memTotal, memFree + buffers + cached)
        let swapTotal = memKV["SwapTotal"] ?? 0
        let swapFree = memKV["SwapFree"] ?? 0

        let memory = MemoryMetrics(
            totalBytes: memTotal,
            availableBytes: memAvailable,
            freeBytes: memFree,
            buffersBytes: buffers,
            cachedBytes: cached,
            swapTotalBytes: swapTotal,
            swapFreeBytes: swapFree
        )

        var procsByUUID: [String: [GPUProcessInfo]] = [:]
        for p in rawGProcs {
            let user = pidUsers[p.pid] ?? "?"
            let shortCmd = friendlyProcessName(from: p.command)
            let info = GPUProcessInfo(
                gpuUUID: p.gpuUUID,
                pid: p.pid,
                user: user,
                usedMemoryMiB: p.usedMiB,
                commandName: shortCmd,
                fullCommand: p.command
            )
            procsByUUID[p.gpuUUID, default: []].append(info)
        }

        let gpus = rawGPUs.sorted { $0.index < $1.index }.map { g in
            let procs = (procsByUUID[g.uuid] ?? []).sorted { $0.usedMemoryMiB > $1.usedMemoryMiB }
            return GPUMetrics(
                index: g.index,
                uuid: g.uuid,
                name: g.name,
                utilizationPercent: g.util,
                memoryControllerPercent: g.memUtil,
                memoryUsedMiB: g.memUsed,
                memoryTotalMiB: g.memTotal,
                temperatureC: g.temp,
                powerDrawW: g.powerDraw,
                powerLimitW: g.powerLimit,
                processes: procs
            )
        }

        let sortedDisks = disks.sorted { lhs, rhs in
            if lhs.mountPoint == "/" { return true }
            if rhs.mountPoint == "/" { return false }
            return lhs.mountPoint < rhs.mountPoint
        }

        return ServerSnapshot(
            hostname: hostname,
            uptimeSeconds: uptimeSeconds,
            cpu: cpu,
            memory: memory,
            gpus: gpus,
            disks: sortedDisks,
            collectedAt: collectedAt,
            latencyMs: latencyMs
        )
    }

    public static func parseCPUStat(_ text: String) -> CPUJiffies? {
        let parts = text.split(whereSeparator: { $0.isWhitespace })
        // Format: cpu user nice system idle iowait irq softirq steal [guest guest_nice]
        guard parts.count >= 5, parts[0] == "cpu" else { return nil }
        let nums = parts.dropFirst().prefix(8).compactMap { UInt64($0) }
        guard nums.count >= 4 else { return nil }
        let total = nums.reduce(0, +)
        let idle = nums[3] + (nums.count > 4 ? nums[4] : 0)
        return CPUJiffies(total: total, idle: idle)
    }

    public static func parseOptionalDouble(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("[") || trimmed.uppercased() == "N/A" {
            return nil
        }
        return Double(trimmed)
    }

    public static func friendlyProcessName(from fullCommand: String) -> String {
        let trimmed = fullCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "proc" }
        let components = trimmed.split(separator: "/").map(String.init)
        guard let last = components.last else { return trimmed }

        // For Python venv paths like /data/.venvs/my_env/bin/python -> my_env/python
        if (last == "python" || last.hasPrefix("python3")), components.count >= 3 {
            let parent = components[components.count - 2]
            let grandparent = components[components.count - 3]
            if parent == "bin", !grandparent.isEmpty, grandparent != "usr", grandparent != "local" {
                if grandparent == ".venv" || grandparent == "venv", components.count >= 4 {
                    return "\(components[components.count - 4])/\(last)"
                }
                return "\(grandparent)/\(last)"
            }
        }
        return last
    }
}
