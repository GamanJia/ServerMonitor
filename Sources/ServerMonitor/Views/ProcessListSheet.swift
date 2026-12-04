import ServerMonitorCore
import SwiftUI

@MainActor
struct ProcessListSheet: View {
    let serverName: String
    let host: String
    let load: () async throws -> ProcessSnapshot

    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: ProcessSnapshot?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var query = ""
    @State private var selectedUser: String?
    @State private var selectedGPUIndex: Int?
    @State private var selectedProcessID: Int?
    @State private var autoRefresh = false
    @State private var sortOrder = [
        KeyPathComparator(\ProcessListRow.process.cpuSortValue, order: .reverse)
    ]

    init(
        serverName: String,
        host: String,
        initialGPUIndex: Int? = nil,
        load: @escaping () async throws -> ProcessSnapshot
    ) {
        self.serverName = serverName
        self.host = host
        self.load = load
        _selectedGPUIndex = State(initialValue: initialGPUIndex)
    }

    private var scopedProcesses: [ServerProcess] {
        let processes = snapshot?.processes ?? []
        guard let selectedGPUIndex else { return processes }
        return processes.filter { process in
            process.gpus.contains { $0.index == selectedGPUIndex }
        }
    }

    private func filteredRows(_ processes: [ServerProcess]) -> [ProcessListRow] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return processes
            .filter { process in
                (selectedUser == nil || process.user == selectedUser) &&
                    (search.isEmpty || process.name.localizedStandardContains(search) ||
                        process.taskName?.localizedStandardContains(search) == true ||
                        process.user.localizedStandardContains(search) || String(process.pid).contains(search))
            }
            .map { ProcessListRow(process: $0, gpuIndex: selectedGPUIndex) }
            .sorted(using: sortOrder + [KeyPathComparator(\ProcessListRow.process.pid)])
    }

    var body: some View {
        let scope = scopedProcesses
        let rows = filteredRows(scope)
        let usage = ProcessUserUsage.summarize(
            scope,
            gpuDataAvailable: snapshot?.gpuDataAvailable == true,
            gpuIndex: selectedGPUIndex
        )
        VStack(alignment: .leading, spacing: 0) {
            header(users: usage.map(\.user))
            Divider()
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help(errorMessage)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
            }
            Group {
                if !usage.isEmpty {
                    ProcessUserSummaryView(usage: usage, selectedUser: $selectedUser)
                    Divider()
                }
                results(rows, scopedCount: scope.count)
            }
            .id(selectedGPUIndex)
            if let row = rows.first(where: { $0.id == selectedProcessID }) {
                Divider()
                ProcessInspectorView(process: row.process) { selectedProcessID = nil }
            }
            Divider()
            footer(visibleCount: rows.count, scopedCount: scope.count)
        }
        .frame(width: 880, height: 610)
        .onChange(of: selectedUser) { _, _ in selectedProcessID = nil }
        .onChange(of: query) { _, _ in selectedProcessID = nil }
        .task { await refresh() }
        .task(id: autoRefresh) {
            guard autoRefresh else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(10), tolerance: .seconds(1))
                } catch {
                    return
                }
                await refresh()
            }
        }
    }

    private func header(users: [String]) -> some View {
        let activeUsers = Set(users + (selectedUser.map { [$0] } ?? []))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(serverName) · 进程")
                        .font(.headline)
                        .lineLimit(1)
                    Text(host)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在采集进程")
                }
                Toggle("每 10 秒刷新", isOn: $autoRefresh)
                    .toggleStyle(.checkbox)
                Button {
                    Task { await refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("搜索进程、任务、用户或 PID", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 300)
                }
                Picker("用户", selection: $selectedUser) {
                    Text("所有用户").tag(nil as String?)
                    ForEach(activeUsers.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { user in
                        Text(user).tag(Optional(user))
                    }
                }
                .frame(maxWidth: 250)
                if let selectedGPUIndex {
                    Button {
                        self.selectedGPUIndex = nil
                    } label: {
                        Label("GPU #\(selectedGPUIndex)", systemImage: "xmark")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("清除 GPU #\(selectedGPUIndex) 筛选")
                    .help("清除 GPU 筛选。筛选时显存只统计当前 GPU，CPU 和 RSS 显示进程整体用量")
                }
                Spacer()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func results(_ rows: [ProcessListRow], scopedCount: Int) -> some View {
        if let snapshot {
            if let selectedGPUIndex, scopedCount == 0 {
                if snapshot.gpuDataAvailable {
                    ContentUnavailableView("GPU #\(selectedGPUIndex) 暂无可见计算进程", systemImage: "list.bullet.rectangle")
                } else {
                    ContentUnavailableView("GPU 进程数据不可用", systemImage: "exclamationmark.triangle")
                }
            } else if snapshot.processes.isEmpty {
                ContentUnavailableView("没有可见进程", systemImage: "list.bullet.rectangle")
            } else if rows.isEmpty {
                ContentUnavailableView("没有匹配的进程", systemImage: "magnifyingglass")
            } else {
                processTable(rows)
            }
        } else if errorMessage == nil {
            ContentUnavailableView("正在读取进程…", systemImage: "clock")
        } else {
            ContentUnavailableView("暂时无法查看进程", systemImage: "list.bullet.rectangle")
        }
    }

    private func processTable(_ rows: [ProcessListRow]) -> some View {
        Table(rows, selection: $selectedProcessID, sortOrder: $sortOrder) {
            TableColumn("进程", value: \.process.name) { row in
                Button {
                    selectedProcessID = row.id
                } label: {
                    Text(row.process.name)
                        .lineLimit(1)
                }
                .buttonStyle(.link)
                .help("查看 \(row.process.name) 的详情")
            }
            .width(min: 145, ideal: 192)

            TableColumn("用户", value: \.process.user) { row in
                Text(row.process.user)
                    .lineLimit(1)
                    .help(row.process.user)
            }
            .width(min: 100, ideal: 120)

            TableColumn("PID", value: \.process.pid) { row in
                metricText(String(row.process.pid))
            }
            .width(min: 55, ideal: 65)

            TableColumn("CPU", value: \.process.cpuSortValue) { row in
                metricText(row.process.cpuPercent.map(percent) ?? "—")
            }
            .width(min: 60, ideal: 70)

            TableColumn("内存 RSS", value: \.process.residentMemoryBytes) { row in
                metricText(Formatters.bytes(row.process.residentMemoryBytes))
            }
            .width(min: 83, ideal: 95)

            TableColumn("内存 %", value: \.process.memoryPercent) { row in
                metricText(percent(row.process.memoryPercent))
            }
            .width(min: 65, ideal: 75)

            TableColumn("GPU 显存", value: \.knownGPUMemoryBytes) { row in
                Text(gpuSummary(row))
                    .monospacedDigit()
                    .lineLimit(1)
                    .help(gpuDescription(row.gpus))
            }
            .width(min: 110, ideal: 145)
        }
        .accessibilityLabel("服务器进程")
    }

    private func footer(visibleCount: Int, scopedCount: Int) -> some View {
        HStack(spacing: 10) {
            if let snapshot {
                if visibleCount == scopedCount {
                    Text("\(visibleCount) 个进程")
                } else {
                    Text("显示 \(visibleCount) / \(scopedCount) 个进程")
                }
                if snapshot.isTruncated {
                    Text("仅显示部分进程")
                        .foregroundStyle(.orange)
                }
                Spacer()
                Text(snapshot.gpuDataAvailable ? "显存仅统计 NVIDIA 计算进程" : "NVIDIA 显存数据不可用")
            } else {
                Spacer()
            }
            Text("CPU 100% = 一个逻辑核心")
            if let snapshot {
                Text("更新于 \(snapshot.collectedAt.formatted(date: .omitted, time: .standard))")
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private func metricText(_ value: String) -> some View {
        Text(value)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    private func gpuSummary(_ row: ProcessListRow) -> String {
        guard row.gpus.count > 1 else { return gpuDescription(row.gpus) }
        let deviceCount = "\(row.gpus.count) 张卡"
        guard row.gpus.allSatisfy({ $0.memoryBytes != nil }) else { return deviceCount }
        return "\(deviceCount) · \(Formatters.bytes(row.knownGPUMemoryBytes))"
    }

    private func gpuDescription(_ gpus: [ProcessGPUUsage]) -> String {
        guard !gpus.isEmpty else { return "—" }
        return gpus.map { gpu in
            "#\(gpu.index) \(gpu.memoryBytes.map(Formatters.bytes) ?? "未知")"
        }.joined(separator: " · ")
    }

    private func refresh() async {
        guard !isLoading, !Task.isCancelled else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await load()
            try Task.checkCancellation()
            if let selectedProcessID,
               let previous = snapshot?.processes.first(where: { $0.id == selectedProcessID }) {
                let current = result.processes.first { $0.id == selectedProcessID }
                if current?.name != previous.name || current?.user != previous.user ||
                    current?.startTimeTicks != previous.startTimeTicks {
                    self.selectedProcessID = nil
                }
            }
            snapshot = result
            errorMessage = nil
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private extension ServerProcess {
    var cpuSortValue: Double { cpuPercent ?? -1 }
}

private struct ProcessListRow: Identifiable {
    let process: ServerProcess
    let gpus: [ProcessGPUUsage]

    var id: Int { process.pid }

    init(process: ServerProcess, gpuIndex: Int?) {
        self.process = process
        gpus = gpuIndex.map { index in process.gpus.filter { $0.index == index } } ?? process.gpus
    }

    var knownGPUMemoryBytes: UInt64 {
        gpus.compactMap(\.memoryBytes).reduce(0) { total, bytes in
            let (sum, overflow) = total.addingReportingOverflow(bytes)
            return overflow ? UInt64.max : sum
        }
    }
}
