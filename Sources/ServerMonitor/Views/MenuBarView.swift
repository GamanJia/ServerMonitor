import ServerMonitorCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var store: MonitorStore
    let onOpenDashboard: () -> Void
    let onQuit: () -> Void

    private var scale: CGFloat {
        CGFloat(store.fontScale.factor)
    }

    private func fs(_ base: CGFloat) -> CGFloat {
        (base * scale).rounded()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                Label("服务器速览", systemImage: "server.rack")
                    .font(.system(size: fs(15), weight: .bold))
                Spacer()
                Text(store.powerStatusDescription)
                    .font(.system(size: fs(12)))
                    .foregroundStyle(.secondary)
            }

            Divider()

            if store.servers.isEmpty {
                Text("尚未配置服务器")
                    .font(.system(size: fs(14)))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 10) {
                    ForEach(store.servers) { state in
                        compactServerRow(state)
                    }
                }
            }

            if !store.diskAlerts.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Label("硬盘空间告警", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: fs(13), weight: .semibold))
                        .foregroundStyle(.orange)
                    ForEach(store.diskAlerts.prefix(4)) { item in
                        HStack {
                            Text("\(item.serverName) \(item.disk.mountPoint)")
                                .lineLimit(1)
                            Spacer()
                            Text("剩 \(Formatters.bytes(item.disk.availableBytes)) (\(Int(item.disk.usedPercent))%)")
                                .fontWeight(.semibold)
                                .foregroundStyle(item.disk.isCritical ? .red : .orange)
                        }
                        .font(.system(size: fs(12.5)).monospacedDigit())
                    }
                }
            }

            Divider()

            // Footer Actions
            HStack(spacing: 8) {
                Button("打开主面板", action: onOpenDashboard)
                    .buttonStyle(.borderedProminent)

                Button {
                    store.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("立即刷新")

                Button {
                    store.isPaused.toggle()
                } label: {
                    Image(systemName: store.isPaused ? "play.fill" : "pause.fill")
                }
                .help(store.isPaused ? "恢复监控" : "暂停监控")

                Spacer()

                Button("退出", action: onQuit)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.system(size: fs(13)))
            }
        }
        .padding(14)
        .frame(width: 430)
    }

    private func compactServerRow(_ state: ServerRuntimeState) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(TelemetryColors.statusColor(state.status))
                    .frame(width: 8, height: 8)
                Text(state.config.name)
                    .font(.system(size: fs(14), weight: .semibold))
                Text(state.config.host)
                    .font(.system(size: fs(12), design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                if let snap = state.snapshot {
                    Text(String(format: "CPU %.0f%%", snap.cpu.usagePercent ?? 0))
                        .font(.system(size: fs(12.5)).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text("RAM剩 \(Formatters.bytes(snap.memory.availableBytes))")
                        .font(.system(size: fs(12.5)).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(state.status.label)
                        .font(.system(size: fs(12.5)))
                        .foregroundStyle(.secondary)
                }
            }

            if let snap = state.snapshot, !snap.gpus.isEmpty {
                HStack(spacing: 5) {
                    ForEach(snap.gpus) { gpu in
                        let util = gpu.utilizationPercent ?? 0
                        let color = TelemetryColors.gpuColor(util: util, vramPct: gpu.memoryUsedPercent)
                        VStack(spacing: 2) {
                            Text("G\(gpu.index)")
                                .font(.system(size: fs(11), weight: .bold, design: .monospaced))
                            Text(gpu.isFree ? "空闲" : "\(Int(gpu.memoryUsedPercent))%")
                                .font(.system(size: fs(11), weight: .medium, design: .monospaced))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(color.opacity(0.16))
                        )
                        .foregroundStyle(color)
                        .help("#\(gpu.index) \(gpu.shortName): 算力 \(Int(util))% | 显存 \(Formatters.mib(gpu.memoryUsedMiB))/\(Formatters.mib(gpu.memoryTotalMiB)) (剩 \(Formatters.mib(gpu.memoryFreeMiB)))")
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }
}
