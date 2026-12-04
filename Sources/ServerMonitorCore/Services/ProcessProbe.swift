import Foundation

enum ProcessProbeError: LocalizedError {
    case paused
    case connectionClosed
    case timedOut
    case invalidResponse
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .paused: return "当前监控已暂停"
        case .connectionClosed: return "SSH 连接已关闭"
        case .timedOut: return "进程采集超时，可重试"
        case .invalidResponse: return "无法读取远程进程，请检查 Linux 的 ps 和 /proc 是否可用"
        case .transport(let message): return message
        }
    }
}

enum ProcessProbe {
    static let beginMarker = "<<<SM_PROCESS_BEGIN>>>"

    // Sample the busiest memory users first when the list exceeds the wire limit.
    // Read procfs CPU counters around a 0.5 s interval, checking process start time against PID reuse.
    // Only a recognized Python script basename or module name is sent for task identification.
    static let script = #"""
printf "<<<SM_PROCESS_BEGIN>>>\n"
sm_clock_ticks=$(getconf CLK_TCK 2>/dev/null)
if LC_ALL=C awk -v ticks="$sm_clock_ticks" -v limit=10000 '
function uptime(    line, fields) {
    if ((getline line < "/proc/uptime") > 0) {
        close("/proc/uptime")
        split(line, fields, " ")
        return fields[1] + 0
    }
    close("/proc/uptime")
    return 0
}
function readProcStat(pid,    path, stat, fields, result) {
    path = "/proc/" pid "/stat"
    result = (getline stat < path)
    close(path)
    if (result <= 0 || !sub(/^.*\) /, "", stat) || split(stat, fields, " ") < 20) return 0
    # The remainder starts at Linux proc stat field 3 (state).
    procState = fields[1]
    procTicks = fields[12] + fields[13]
    procStart = fields[20]
    return (procStart ~ /^[0-9]+$/)
}
function isPython(name) {
    return (name ~ /^(python|pypy)([0-9]+(\.[0-9]+)*)?$/)
}
function scriptBasename(arg) {
    if (arg ~ /^-/ || arg ~ /[[:cntrl:]]/ || arg !~ /\.py[wz]?$/) return ""
    sub(/^.*\//, "", arg)
    return (length(arg) <= 128 && arg !~ /^-|^\.py[wz]?$/) ? arg : ""
}
function pythonTask(pid, expectedStart,    path, separator, argv0, arg, candidate, i) {
    path = "/proc/" pid "/cmdline"
    separator = RS
    RS = "\0"
    if (length(RS) != 1) {
        RS = separator
        return ""
    }
    if ((getline argv0 < path) > 0) {
        sub(/^.*\//, "", argv0)
        if (isPython(argv0)) {
            for (i = 0; i < 10 && (getline arg < path) > 0; i++) {
                if (arg == "-m") {
                    if ((getline arg < path) > 0 && length(arg) <= 128 &&
                        arg ~ /^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$/) candidate = arg
                    break
                }
                if (arg == "--") {
                    if ((getline arg < path) > 0) candidate = scriptBasename(arg)
                    break
                }
                if (arg ~ /^-[bBdEiIOPqRsSuvx]+$/) continue
                candidate = scriptBasename(arg)
                break
            }
        }
    }
    close(path)
    RS = separator
    if (candidate != "" && readProcStat(pid) && procStart == expectedStart) return candidate
    return ""
}
BEGIN {
    while ((getline line < "/proc/meminfo") > 0) {
        if (line ~ /^MemTotal:/) {
            split(line, fields, " ")
            total = fields[2] + 0
            break
        }
    }
    close("/proc/meminfo")
    if (total <= 0) exit 1

    # Keep the listing UTF-8 and AWK numeric output locale-independent.
    ps = "env LC_ALL=C.UTF-8 ps -ww -e -o pid=,euser:128=,rss=,comm= --sort=-rss"
    firstSample = ps " | head -n " limit
    if (ticks > 0 && (start = uptime()) > 0) {
        while ((firstSample | getline line) > 0) {
            split(line, fields, " ")
            pid = fields[1]
            if (pid ~ /^[0-9]+$/ && readProcStat(pid)) {
                oldTicks[pid] = procTicks
                oldStart[pid] = procStart
            }
        }
        close(firstSample)
        start = (start + uptime()) / 2
        system("sleep 0.5")
    }

    secondSample = ps " | head -n " (limit + 1)
    finish = uptime()
    while ((secondSample | getline line) > 0) {
        if (++count > limit) break
        if (!match(line, /^[[:space:]]*[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+[0-9]+[[:space:]]+/)) continue
        split(substr(line, 1, RLENGTH), fields, " ")
        pid = fields[1]
        pids[++rows] = pid
        users[pid] = fields[2]
        rss[pid] = fields[3]
        name = substr(line, RLENGTH + 1, 128)
        gsub(/[[:cntrl:]]/, " ", name)
        names[pid] = name
        if (readProcStat(pid)) {
            states[pid] = procState
            starts[pid] = procStart
            if ((pid in oldStart) && oldStart[pid] == procStart && procTicks >= oldTicks[pid]) {
                deltas[pid] = procTicks - oldTicks[pid]
            }
            if (isPython(name)) tasks[pid] = pythonTask(pid, starts[pid])
        }
    }
    close(secondSample)
    if (rows == 0) exit 1
    finish = (finish + uptime()) / 2
    elapsed = finish - start

    printf "MEMTOTAL:%.0f\n", total
    if (count > limit) print "TRUNCATED:1"
    for (i = 1; i <= rows; i++) {
        pid = pids[i]
        cpu = "-"
        if ((pid in deltas) && elapsed >= 0.1) cpu = sprintf("%.2f", 100 * deltas[pid] / ticks / elapsed)
        age = "-"
        if ((pid in starts) && ticks > 0 && finish > 0 && finish >= starts[pid] / ticks) {
            age = sprintf("%.0f", int(finish - starts[pid] / ticks))
        }
        printf "PROC:%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n",
            pid, users[pid], cpu, rss[pid], names[pid], states[pid], age, starts[pid], tasks[pid]
    }
}
' </dev/null 2>/dev/null; then
    printf "RESULT:ok\n"
    if command -v nvidia-smi >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
        sm_gpu_data=$(LC_ALL=C timeout -k 1s 2s sh -c '
            cards=$(nvidia-smi --query-gpu=index,uuid --format=csv,noheader,nounits) || exit 1
            compute=$(nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits) || exit 1
            printf "%s\n" "$cards" | awk "NF && NR <= 256 {print \"GPU:\" \$0}"
            printf "%s\n" "$compute" | awk "NF && NR <= 10000 {print \"VRAM:\" \$0}"
        ' </dev/null 2>/dev/null) && printf "GPUOK\n%s\n" "$sm_gpu_data"
    fi
else
    printf "RESULT:error\n"
fi
printf "<<<SM_END>>>\n"
"""#

    private struct Row {
        let pid: Int
        let user: String
        let name: String
        let cpuPercent: Double?
        let residentMemoryBytes: UInt64
        let taskName: String?
        let elapsedSeconds: Double?
        let stateCode: String?
        let startTimeTicks: UInt64?
    }

    static func parse(_ lines: [String], collectedAt: Date) -> Result<ProcessSnapshot, Error> {
        guard lines.first == beginMarker, lines.last == MetricsParser.endMarker else {
            return .failure(ProcessProbeError.invalidResponse)
        }

        var succeeded = false
        var totalMemoryKiB: UInt64 = 0
        var rows: [Row] = []
        var seenPIDs = Set<Int>()
        var isTruncated = false
        var gpuSucceeded = false
        var gpuIndices: [String: Int] = [:]
        var gpuRows: [(uuid: String, pid: Int, memoryBytes: UInt64?)] = []

        for line in lines {
            if line.hasPrefix("PROC:") {
                let fields = line.dropFirst(5).split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count == 5 || fields.count == 9, let pid = Int(fields[0]), pid > 0,
                      !fields[1].isEmpty, let residentKiB = UInt64(fields[3]),
                      let residentBytes = bytes(from: residentKiB, multiplier: 1024),
                      seenPIDs.insert(pid).inserted else { continue }
                let cpu = Double(fields[2]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                let name = fields[4].trimmingCharacters(in: .whitespaces)
                let state = fields.count == 9 && fields[5].count == 1 ? fields[5].first : nil
                let elapsed = (fields.count == 9 ? Double(fields[6]) : nil).flatMap {
                    $0.isFinite && $0 >= 0 && $0 < Double(Int.max) ? $0 : nil
                }
                let startTime = fields.count == 9 ? UInt64(fields[7]) : nil
                let task = fields.count == 9 ? fields[8].trimmingCharacters(in: .whitespaces) : ""
                let validTask = !task.isEmpty && task.utf8.count <= 128 && !task.contains("/") &&
                    task.rangeOfCharacter(from: .controlCharacters) == nil
                rows.append(Row(pid: pid, user: String(fields[1]), name: name.isEmpty ? "未知" : name,
                                cpuPercent: cpu, residentMemoryBytes: residentBytes,
                                taskName: validTask ? task : nil, elapsedSeconds: elapsed,
                                stateCode: state.flatMap { $0.isASCII && $0.isLetter ? String($0) : nil },
                                startTimeTicks: startTime))
            } else if line.hasPrefix("MEMTOTAL:") {
                totalMemoryKiB = UInt64(line.dropFirst(9)) ?? 0
            } else if line.hasPrefix("GPU:") {
                let fields = csvFields(in: line.dropFirst(4))
                guard fields.count == 2, let index = Int(fields[0]), index >= 0, !fields[1].isEmpty else { continue }
                gpuIndices[fields[1]] = index
            } else if line.hasPrefix("VRAM:") {
                let fields = csvFields(in: line.dropFirst(5))
                guard fields.count == 3, let pid = Int(fields[1]), pid > 0 else { continue }
                let memory = UInt64(fields[2]).flatMap { bytes(from: $0, multiplier: 1_048_576) }
                gpuRows.append((uuid: fields[0], pid: pid, memoryBytes: memory))
            } else {
                switch line {
                case "RESULT:ok": succeeded = true
                case "TRUNCATED:1": isTruncated = true
                case "GPUOK": gpuSucceeded = true
                default: break
                }
            }
        }

        guard succeeded, totalMemoryKiB > 0, !rows.isEmpty else {
            return .failure(ProcessProbeError.invalidResponse)
        }

        let gpuDataAvailable = gpuSucceeded && !gpuIndices.isEmpty
        var gpusByPID: [Int: [Int: ProcessGPUUsage]] = [:]
        if gpuDataAvailable {
            for gpuRow in gpuRows {
                guard seenPIDs.contains(gpuRow.pid), let index = gpuIndices[gpuRow.uuid] else { continue }
                let existing = gpusByPID[gpuRow.pid]?[index]
                if let existingMemory = existing?.memoryBytes, existingMemory >= (gpuRow.memoryBytes ?? 0) { continue }
                gpusByPID[gpuRow.pid, default: [:]][index] = ProcessGPUUsage(index: index, memoryBytes: gpuRow.memoryBytes)
            }
        }

        let totalMemory = Double(totalMemoryKiB) * 1024
        let processes = rows.map { row in
            let gpus = gpusByPID[row.pid, default: [:]].values.sorted { $0.index < $1.index }
            return ServerProcess(
                pid: row.pid, user: row.user, name: row.name, cpuPercent: row.cpuPercent,
                memoryPercent: 100 * Double(row.residentMemoryBytes) / totalMemory,
                residentMemoryBytes: row.residentMemoryBytes, gpus: gpus,
                taskName: row.taskName, elapsedSeconds: row.elapsedSeconds, stateCode: row.stateCode,
                startTimeTicks: row.startTimeTicks
            )
        }
        return .success(ProcessSnapshot(
            collectedAt: collectedAt, processes: processes, isTruncated: isTruncated,
            gpuDataAvailable: gpuDataAvailable
        ))
    }

    private static func csvFields(in line: Substring) -> [String] {
        line.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func bytes(from value: UInt64, multiplier: UInt64) -> UInt64? {
        let (bytes, overflow) = value.multipliedReportingOverflow(by: multiplier)
        return overflow ? nil : bytes
    }
}
