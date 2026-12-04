import AppKit
import ServerMonitorCore
import SwiftUI

struct ServerCardView: View {
    let state: ServerRuntimeState
    let showSystemDisks: Bool
    let fontScale: CGFloat
    let onRefresh: () -> Void
    let onViewProcesses: (Int?) -> Void
    let onEdit: () -> Void
    let onToggleEnabled: () -> Void

    @State private var copiedSSH = false

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private func fs(_ base: CGFloat) -> CGFloat {
        (base * fontScale).rounded()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection

            if let err = state.lastError, !state.status.isOnline, state.config.enabled {
                errorBanner(err)
            }

            if let snap = state.snapshot {
                cpuAndMemoryRow(snap)

                if !snap.gpus.isEmpty {
                    gpuSection(snap)
                }

                let disks = showSystemDisks ? snap.disks : snap.visibleDisks
                if !disks.isEmpty {
                    diskSection(disks)
                }
            } else if state.config.enabled {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(state.status == .connecting ? "正在建立持久 SSH 连接并采集指标..." : "等待采集数据...")
                        .font(.system(size: fs(14)))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
            } else {
                Text("此节点已暂停监控，点击右侧启用按钮可随时恢复。")
                    .font(.system(size: fs(14)))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private var borderColor: Color {
        if let snap = state.snapshot, snap.visibleDisks.contains(where: \.isCritical) {
            return Color(nsColor: .systemRed).opacity(0.35)
        }
        if case .offline = state.status {
            return Color(nsColor: .systemRed).opacity(0.4)
        }
        return Color.primary.opacity(0.08)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(TelemetryColors.statusColor(state.status))
                .frame(width: 10, height: 10)

            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(state.config.name)
                    .font(.system(size: fs(18), weight: .bold))
                Text(state.config.host)
                    .font(.system(size: fs(14), design: .monospaced))
                    .foregroundStyle(.secondary)
                if let snap = state.snapshot, !snap.hostname.isEmpty {
                    Text("(\(snap.hostname))")
                        .font(.system(size: fs(13)))
                        .foregroundStyle(.secondary)
                }
                statusBadge
            }

            Spacer()

            if let snap = state.snapshot {
                HStack(spacing: 14) {
                    Label(Formatters.uptime(snap.uptimeSeconds), systemImage: "clock")
                    Label("\(snap.latencyMs)ms", systemImage: "bolt.horizontal")
                    Text(Self.timeFormatter.string(from: snap.collectedAt))
                }
                .font(.system(size: fs(13)).monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Button {
                    onViewProcesses(nil)
                } label: {
                    Label("进程", systemImage: "list.bullet.rectangle")
                        .font(.system(size: fs(13)))
                }
                .buttonStyle(.bordered)
                .disabled(!state.config.enabled)
                .help("查看这台服务器的进程与资源占用")

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.config.sshCommandHint, forType: .string)
                    copiedSSH = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedSSH = false
                    }
                } label: {
                    Image(systemName: copiedSSH ? "checkmark" : "terminal")
                        .font(.system(size: fs(13)))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.borderless)
                .help("复制 SSH 命令: \(state.config.sshCommandHint)")

                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: fs(13)))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.borderless)
                .help("立即刷新该服务器")

                Button(action: onToggleEnabled) {
                    Image(systemName: state.config.enabled ? "pause.circle" : "play.circle")
                        .font(.system(size: fs(13)))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.borderless)
                .help(state.config.enabled ? "暂停监控该节点" : "恢复监控该节点")

                Button(action: onEdit) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: fs(13)))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.borderless)
                .help("编辑服务器配置")
            }
        }
    }

    private var statusBadge: some View {
        let color = TelemetryColors.statusColor(state.status)
        return Text(state.status.label)
            .font(.system(size: fs(12), weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: fs(14)))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: fs(13)))
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(2)
            Spacer()
            Button("重连", action: onRefresh)
                .buttonStyle(.bordered)
                .controlSize(.regular)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.1))
        )
    }

    // MARK: - CPU & Memory Row

    private func cpuAndMemoryRow(_ snap: ServerSnapshot) -> some View {
        HStack(spacing: 14) {
            // CPU Box
            let cpuPct = snap.cpu.usagePercent ?? 0
            let cpuColor = TelemetryColors.usageColor(cpuPct)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Label("CPU", systemImage: "cpu")
                        .font(.system(size: fs(15), weight: .semibold))
                    Spacer()
                    Text(snap.cpu.usagePercent.map { String(format: "%.1f%%", $0) } ?? "--")
                        .font(.system(size: fs(24), weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(cpuColor)
                }

                UsageBar(percent: cpuPct, color: cpuColor, height: 7)

                HStack {
                    Text("\(snap.cpu.cores) 核")
                    Spacer()
                    Text(String(format: "负载 %.2f / %.2f / %.2f", snap.cpu.load1, snap.cpu.load5, snap.cpu.load15))
                }
                .font(.system(size: fs(13)).monospacedDigit())
                .foregroundStyle(.secondary)

                SparklineView(values: state.cpuHistory.values, color: cpuColor, height: 30)
            }
            .padding(13)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.038))
            )

            // Memory Box
            let memPct = snap.memory.usedPercent
            let memColor = TelemetryColors.usageColor(memPct)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label("内存", systemImage: "memorychip")
                        .font(.system(size: fs(15), weight: .semibold))
                    Spacer()
                    Text("可用 \(Formatters.bytes(snap.memory.availableBytes))")
                        .font(.system(size: fs(14), weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color(nsColor: .systemGreen))
                    Text(String(format: "%.1f%%", memPct))
                        .font(.system(size: fs(24), weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(memColor)
                }

                UsageBar(percent: memPct, color: memColor, height: 7)

                HStack {
                    Text("已用 \(Formatters.bytes(snap.memory.usedBytes)) / \(Formatters.bytes(snap.memory.totalBytes))")
                    Spacer()
                    if snap.memory.swapTotalBytes > 0 {
                        Text("Swap \(Formatters.bytes(snap.memory.swapUsedBytes))/\(Formatters.bytes(snap.memory.swapTotalBytes))")
                            .foregroundStyle(snap.memory.swapUsedPercent > 80 ? .orange : .secondary)
                    }
                }
                .font(.system(size: fs(13)).monospacedDigit())
                .foregroundStyle(.secondary)

                SparklineView(values: state.memoryHistory.values, color: memColor, height: 30)
            }
            .padding(13)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.038))
            )
        }
    }

    // MARK: - GPU Grid

    private func gpuSection(_ snap: ServerSnapshot) -> some View {
        let freeCount = snap.gpus.filter(\.isFree).count
        let totalPower = snap.gpus.compactMap(\.powerDrawW).reduce(0, +)
        let minTileWidth = max(310, 330 * fontScale)
        let columns = [GridItem(.adaptive(minimum: minTileWidth, maximum: 540), spacing: 12)]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label("GPU (\(snap.gpus.count) 张)", systemImage: "square.grid.2x2")
                    .font(.system(size: fs(15), weight: .semibold))

                Text(freeCount > 0 ? "\(freeCount) 张空闲" : "全部占用")
                    .font(.system(size: fs(12.5), weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(
                            (freeCount > 0 ? Color(nsColor: .systemGreen) : Color.secondary).opacity(0.16)
                        )
                    )
                    .foregroundStyle(freeCount > 0 ? Color(nsColor: .systemGreen) : Color.secondary)

                Spacer()

                if totalPower > 0 {
                    Text(String(format: "总功耗 %.0f W", totalPower))
                        .font(.system(size: fs(13)).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(snap.gpus) { gpu in
                    gpuTile(gpu)
                }
            }
        }
    }

    private func gpuTile(_ gpu: GPUMetrics) -> some View {
        let util = gpu.utilizationPercent ?? 0
        let vramPct = gpu.memoryUsedPercent
        let accent = TelemetryColors.gpuColor(util: util, vramPct: vramPct)

        return VStack(alignment: .leading, spacing: 9) {
            // Top Header: Index + Name + Free Pill + Temp & Power
            HStack(spacing: 7) {
                Text("#\(gpu.index)")
                    .font(.system(size: fs(13), weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(accent.opacity(0.18)))
                    .foregroundStyle(accent)

                Text(gpu.shortName)
                    .font(.system(size: fs(14.5), weight: .semibold))
                    .lineLimit(1)

                if gpu.isFree {
                    Text("空闲")
                        .font(.system(size: fs(12), weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(nsColor: .systemGreen).opacity(0.18)))
                        .foregroundStyle(Color(nsColor: .systemGreen))
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    if let temp = gpu.temperatureC {
                        Text("\(Int(temp))°C")
                            .fontWeight(.medium)
                            .foregroundStyle(TelemetryColors.temperatureColor(temp))
                    }
                    if let pDraw = gpu.powerDrawW {
                        if let pLim = gpu.powerLimitW, pLim > 0 {
                            Text("\(Int(pDraw))/\(Int(pLim))W")
                        } else {
                            Text("\(Int(pDraw))W")
                        }
                    }
                }
                .font(.system(size: fs(13)).monospacedDigit())
                .foregroundStyle(.secondary)
            }

            // Compute Util Row
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("算力")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(gpu.utilizationPercent.map { String(format: "%.0f%%", $0) } ?? "N/A")
                        .fontWeight(.semibold)
                }
                .font(.system(size: fs(13)).monospacedDigit())
                UsageBar(percent: util, color: TelemetryColors.usageColor(util), height: 6)
            }

            // VRAM Row
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text("显存")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Formatters.mib(gpu.memoryUsedMiB)) / \(Formatters.mib(gpu.memoryTotalMiB))")
                        .fontWeight(.semibold)
                    Text("(剩 \(Formatters.mib(gpu.memoryFreeMiB)))")
                        .foregroundStyle(gpu.memoryUsedPercent < 15 ? Color(nsColor: .systemGreen) : .secondary)
                }
                .font(.system(size: fs(13)).monospacedDigit())
                UsageBar(percent: vramPct, color: TelemetryColors.usageColor(vramPct), height: 6)
            }

            // Sparkline if > 1 sample collected
            if let hist = state.gpuUtilHistory[gpu.index], hist.values.count > 1 {
                SparklineView(values: hist.values, color: accent, height: 22)
            }

            // Active GPU Processes
            if !gpu.processes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(gpu.processes.prefix(3)) { proc in
                        HStack(spacing: 6) {
                            Text(proc.user)
                                .font(.system(size: fs(12), weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.09)))
                            Text(proc.commandName)
                                .font(.system(size: fs(12.5)))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(Formatters.mib(proc.usedMemoryMiB))
                                .font(.system(size: fs(12.5), weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .help("用户: \(proc.user) | PID: \(proc.pid) | 显存: \(Int(proc.usedMemoryMiB)) MiB\n命令: \(proc.fullCommand)")
                    }
                }
                .padding(.top, 2)
            }

            HStack(spacing: 8) {
                if gpu.processes.isEmpty {
                    Text("无计算进程")
                        .foregroundStyle(.secondary)
                } else if gpu.processes.count > 3 {
                    Text("+\(gpu.processes.count - 3) 个其他进程")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    onViewProcesses(gpu.index)
                } label: {
                    Label("查看进程", systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.borderless)
                .disabled(!state.config.enabled)
                .accessibilityLabel("查看 GPU #\(gpu.index) 的进程")
                .help("查看这张 GPU 的计算进程与显存占用")
            }
            .font(.system(size: fs(12.5)))
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(gpu.isFree ? Color(nsColor: .systemGreen).opacity(0.06) : Color.primary.opacity(0.038))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(gpu.isFree ? Color(nsColor: .systemGreen).opacity(0.32) : Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    // MARK: - Disk Remaining Section

    private func diskSection(_ disks: [DiskMetrics]) -> some View {
        let minDiskWidth = max(250, 270 * fontScale)
        let columns = [GridItem(.adaptive(minimum: minDiskWidth, maximum: 440), spacing: 12)]

        return VStack(alignment: .leading, spacing: 10) {
            Label("硬盘剩余空间", systemImage: "internaldrive")
                .font(.system(size: fs(15), weight: .semibold))

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(disks) { disk in
                    let color = TelemetryColors.diskColor(disk.usedPercent)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(disk.mountPoint)
                                .font(.system(size: fs(14), weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text("剩 \(Formatters.bytes(disk.availableBytes))")
                                .font(.system(size: fs(14.5), weight: .bold).monospacedDigit())
                                .foregroundStyle(disk.isCritical ? Color(nsColor: .systemRed) : (disk.isWarning ? Color(nsColor: .systemOrange) : .primary))
                        }

                        UsageBar(percent: disk.usedPercent, color: color, height: 6.5)

                        HStack {
                            Text("共 \(Formatters.bytes(disk.totalBytes))")
                            Spacer()
                            Text(String(format: "已用 %.0f%%", disk.usedPercent))
                                .fontWeight(disk.isCritical ? .semibold : .regular)
                                .foregroundStyle(disk.isCritical ? Color(nsColor: .systemRed) : .secondary)
                        }
                        .font(.system(size: fs(12.5)).monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .padding(11)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(disk.isCritical ? Color(nsColor: .systemRed).opacity(0.08) : Color.primary.opacity(0.035))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(disk.isCritical ? Color(nsColor: .systemRed).opacity(0.35) : Color.clear, lineWidth: 1)
                    )
                    .help("设备: \(disk.filesystem)\n挂载点: \(disk.mountPoint)\n剩余: \(Formatters.bytes(disk.availableBytes)) / 总计: \(Formatters.bytes(disk.totalBytes))")
                }
            }
        }
    }
}
