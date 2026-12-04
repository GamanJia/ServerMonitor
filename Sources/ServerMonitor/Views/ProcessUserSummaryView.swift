import ServerMonitorCore
import SwiftUI

struct ProcessUserSummaryView: View {
    let usage: [ProcessUserUsage]
    @Binding var selectedUser: String?

    @State private var isExpanded = true
    @State private var sortOrder = [
        KeyPathComparator(\ProcessUserUsage.gpuSortValue, order: .reverse),
        KeyPathComparator(\ProcessUserUsage.cpuSortValue, order: .reverse)
    ]

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Table(
                usage.sorted(using: sortOrder + [KeyPathComparator(\ProcessUserUsage.user)]),
                selection: $selectedUser,
                sortOrder: $sortOrder
            ) {
                TableColumn("用户", value: \.user) { entry in
                    Button {
                        selectedUser = entry.user
                    } label: {
                        Text(entry.user)
                            .lineLimit(1)
                    }
                    .buttonStyle(.link)
                    .help("显示 \(entry.user) 的进程")
                }
                .width(min: 125, ideal: 220)

                TableColumn("进程数", value: \.processCount) { entry in
                    number(String(entry.processCount))
                }
                .width(min: 65, ideal: 90)

                TableColumn("CPU 合计", value: \.cpuSortValue) { entry in
                    let total = entry.cpuPercent.map { $0.formatted(.number.precision(.fractionLength(1))) + "%" }
                    number(usageLabel(total, incomplete: entry.isCPUIncomplete))
                        .help(entry.isCPUIncomplete ? "部分进程的 CPU 用量尚未采样" : "CPU 用量合计")
                }
                .width(min: 85, ideal: 120)

                TableColumn("RSS 合计", value: \.residentMemoryBytes) { entry in
                    number(Formatters.bytes(entry.residentMemoryBytes))
                }
                .width(min: 85, ideal: 120)

                TableColumn("显存合计", value: \.gpuSortValue) { entry in
                    let total = entry.gpuMemoryBytes.map { $0 == 0 ? "0 MB" : Formatters.bytes($0) }
                    number(usageLabel(total, incomplete: entry.isGPUMemoryIncomplete))
                        .help(entry.isGPUMemoryIncomplete ? "部分 GPU 的显存用量未知" : "可见 NVIDIA 计算进程显存合计")
                }
                .width(min: 85, ideal: 125)
            }
            .frame(height: 130)
            .accessibilityLabel("按用户汇总资源")
            .padding(.top, 5)
        } label: {
            HStack {
                Text("按用户汇总")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("选择用户筛选进程 · RSS 合计可能重复计入共享内存")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    private func number(_ value: String) -> some View {
        Text(value)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func usageLabel(_ total: String?, incomplete: Bool) -> String {
        guard let total else { return "—" }
        return incomplete ? "≥\(total)" : total
    }
}

private extension ProcessUserUsage {
    var cpuSortValue: Double { cpuPercent ?? -1 }
    var gpuSortValue: Double { gpuMemoryBytes.map(Double.init) ?? -1 }
}
