import ServerMonitorCore
import SwiftUI

struct ProcessInspectorView: View {
    let process: ServerProcess
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(process.name) · PID \(String(process.pid))")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .help(process.name)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("关闭进程详情")
                .accessibilityLabel("关闭进程详情")
            }
            HStack(spacing: 18) {
                field("任务", value: process.taskName ?? "—")
                field("运行时长", value: elapsedLabel)
                field("状态", value: stateLabel)
                Spacer(minLength: 0)
            }
            if !process.gpus.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        Text("显存")
                            .foregroundStyle(.secondary)
                        ForEach(process.gpus) { gpu in
                            Text("GPU #\(gpu.index)  \(gpu.memoryBytes.map(Formatters.bytes) ?? "未知")")
                                .monospacedDigit()
                                .fixedSize()
                        }
                    }
                }
                .scrollIndicators(.never)
                .font(.caption)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.35))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("进程详情")
    }

    private func field(_ label: String, value: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value)
                .lineLimit(1)
                .help(value)
        }
        .font(.caption)
    }

    private var elapsedLabel: String {
        guard let seconds = process.elapsedSeconds, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        if seconds < 60 { return "\(Int(seconds)) 秒" }
        return Formatters.uptime(seconds)
    }

    private var stateLabel: String {
        switch process.stateCode {
        case "R": return "运行中 (R)"
        case "S": return "休眠 (S)"
        case "D": return "不可中断等待 (D)"
        case "T", "t": return "已停止 (\(process.stateCode ?? "T"))"
        case "Z": return "僵尸 (Z)"
        case "I": return "空闲 (I)"
        case "X", "x": return "已退出 (\(process.stateCode ?? "X"))"
        case let code?: return code
        case nil: return "—"
        }
    }
}
