import ServerMonitorCore
import SwiftUI

struct DashboardView: View {
    @ObservedObject var store: MonitorStore
    @State private var editingServer: ServerConfig?
    @State private var processTarget: ProcessTarget?
    @State private var isAddingServer = false
    @State private var filterMode: FilterMode = .all
    @State private var importMessage: String?

    enum FilterMode: String, CaseIterable, Identifiable {
        case all = "全部节点"
        case freeGPU = "有空闲 GPU"
        case diskAlert = "硬盘告警"
        var id: String { rawValue }
    }

    private struct ProcessTarget: Identifiable {
        let id: String
        let name: String
        let host: String
        let gpuIndex: Int?
    }

    private var scale: CGFloat {
        CGFloat(store.fontScale.factor)
    }

    private func fs(_ base: CGFloat) -> CGFloat {
        (base * scale).rounded()
    }

    private var filteredServers: [ServerRuntimeState] {
        switch filterMode {
        case .all:
            return store.servers
        case .freeGPU:
            return store.servers.filter { ($0.snapshot?.gpus.contains(where: \.isFree) ?? false) }
        case .diskAlert:
            return store.servers.filter { ($0.snapshot?.visibleDisks.contains(where: { $0.isCritical || $0.isWarning }) ?? false) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topControlBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    clusterSummaryStrip
                    filterRow

                    if filteredServers.isEmpty {
                        emptyStateView
                    } else {
                        LazyVStack(spacing: 16) {
                            ForEach(filteredServers) { state in
                                ServerCardView(
                                    state: state,
                                    showSystemDisks: store.showSystemDisks,
                                    fontScale: scale,
                                    onRefresh: { store.refreshServer(id: state.id) },
                                    onViewProcesses: { gpuIndex in
                                        processTarget = ProcessTarget(
                                            id: state.id,
                                            name: state.config.name,
                                            host: state.config.host,
                                            gpuIndex: gpuIndex
                                        )
                                    },
                                    onEdit: { editingServer = state.config },
                                    onToggleEnabled: { store.toggleServerEnabled(id: state.id) }
                                )
                            }
                        }
                    }
                }
                .padding(18)
            }
        }
        .frame(minWidth: 960, minHeight: 660)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $isAddingServer) {
            ServerEditorSheet(mode: .add) { newConfig in
                store.addServer(newConfig)
            }
        }
        .sheet(item: $editingServer) { config in
            ServerEditorSheet(
                mode: .edit(config),
                onSave: { updated in store.updateServer(updated) },
                onDelete: { store.deleteServer(id: config.id) }
            )
        }
        .sheet(item: $processTarget) { target in
            ProcessListSheet(
                serverName: target.name,
                host: target.host,
                initialGPUIndex: target.gpuIndex,
                load: { try await store.fetchProcesses(serverID: target.id) }
            )
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "server.rack")
                    .font(.system(size: fs(20), weight: .semibold))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("内网服务器监控")
                        .font(.system(size: fs(16), weight: .bold))
                    HStack(spacing: 6) {
                        Image(systemName: store.isLowPowerMode || store.isPaused ? "leaf.fill" : "leaf")
                            .font(.system(size: fs(12)))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                        Text(store.powerStatusDescription)
                        if store.localMemoryMB > 0 {
                            Text("·")
                            Text(String(format: "本机占用 %.0f MB", store.localMemoryMB))
                        }
                    }
                    .font(.system(size: fs(12)).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 9) {
                // Font size picker
                HStack(spacing: 4) {
                    Text("字号")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Picker("字号", selection: $store.fontScale) {
                        ForEach(UIFontScale.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 138)
                }
                .help("快速切换界面字体大小")

                Picker("刷新频率", selection: $store.refreshInterval) {
                    ForEach(RefreshInterval.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 88)
                .help("设置活跃时的刷新间隔（后台隐藏会自动降频或暂停以省电）")

                Toggle("隐藏暂停", isOn: $store.pauseWhenHidden)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .help("关闭主窗口且未打开菜单栏弹窗时完全暂停采样（0 唤醒）")

                Divider().frame(height: 18)

                Button {
                    store.isPaused.toggle()
                } label: {
                    Label(store.isPaused ? "恢复" : "暂停", systemImage: store.isPaused ? "play.fill" : "pause.fill")
                }

                Button {
                    store.refreshNow()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)

                Button {
                    isAddingServer = true
                } label: {
                    Label("添加服务器", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7))
    }

    // MARK: - Cluster Summary Strip

    private var clusterSummaryStrip: some View {
        let freeVRAMMiB = max(0, store.totalVRAMMiB - store.usedVRAMMiB)
        return HStack(spacing: 12) {
            summaryCard(
                title: "在线节点",
                value: "\(store.onlineCount) / \(store.enabledServers.count)",
                subtitle: store.onlineCount == store.enabledServers.count ? "全部连接正常" : "部分节点离线/连接中",
                icon: "network",
                accent: store.onlineCount == store.enabledServers.count ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange)
            )

            summaryCard(
                title: "空闲 GPU",
                value: "\(store.freeGPUCount) / \(store.totalGPUCount)",
                subtitle: "显存<10% 且算力<15%",
                icon: "square.grid.2x2",
                accent: store.freeGPUCount > 0 ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange)
            )

            summaryCard(
                title: "集群可用显存",
                value: Formatters.mib(freeVRAMMiB),
                subtitle: "总显存 \(Formatters.mib(store.totalVRAMMiB))",
                icon: "square.stack.3d.up",
                accent: Color(nsColor: .systemBlue)
            )

            summaryCard(
                title: "集群可用内存",
                value: Formatters.bytes(store.availableRAMBytes),
                subtitle: "总内存 \(Formatters.bytes(store.totalRAMBytes))",
                icon: "memorychip",
                accent: Color(nsColor: .systemTeal)
            )

            summaryCard(
                title: "硬盘空间告警",
                value: store.diskAlerts.isEmpty ? "正常" : "\(store.diskAlerts.count) 个分区",
                subtitle: store.criticalDiskCount > 0 ? "\(store.criticalDiskCount) 个严重不足 (≥90%)" : (store.diskAlerts.isEmpty ? "所有数据盘充足" : "存在 ≥80% 分区"),
                icon: "internaldrive",
                accent: store.criticalDiskCount > 0 ? Color(nsColor: .systemRed) : (store.diskAlerts.isEmpty ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
            )
        }
    }

    private func summaryCard(title: String, value: String, subtitle: String, icon: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: fs(13)))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: fs(13), weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: fs(23), weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: fs(12)))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Filter Row

    private var filterRow: some View {
        HStack {
            Picker("筛选", selection: $filterMode) {
                ForEach(FilterMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)

            Spacer()

            Toggle("显示 /boot 等系统分区", isOn: $store.showSystemDisks)
                .toggleStyle(.checkbox)
                .font(.system(size: fs(13)))
                .foregroundStyle(.secondary)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: store.servers.isEmpty ? "server.rack" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(store.servers.isEmpty ? "尚未添加任何远程服务器" : "当前筛选条件下没有匹配的服务器")
                .font(.system(size: fs(17), weight: .semibold))
                .foregroundStyle(.primary)
            if store.servers.isEmpty {
                Text("支持 SSH 密钥免密或密码登录，无需在远程服务器安装任何 Agent。")
                    .font(.system(size: fs(13.5)))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button {
                        isAddingServer = true
                    } label: {
                        Label("手动添加服务器", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        let count = store.importFromSSHConfig()
                        importMessage = count > 0 ? "已从 ~/.ssh/config 导入 \(count) 台服务器" : "未在 ~/.ssh/config 中发现可导入的新主机"
                    } label: {
                        Label("从 ~/.ssh/config 导入", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                if let msg = importMessage {
                    Text(msg)
                        .font(.system(size: fs(13)))
                        .foregroundStyle(.secondary)
                }
            } else {
                Button("显示全部节点") { filterMode = .all }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }
}
