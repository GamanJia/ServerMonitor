import AppKit
import Foundation
import ServerMonitorCore

// Parse optional CLI flags before launching GUI or CLI mode
let cliArgs = CommandLine.arguments
var runOnceCLI = false

var idx = 1
while idx < cliArgs.count {
    let arg = cliArgs[idx]
    if arg == "--once" {
        runOnceCLI = true
    } else if arg == "--config", idx + 1 < cliArgs.count {
        ServerConfigStore.customConfigURL = URL(fileURLWithPath: cliArgs[idx + 1])
        idx += 1
    } else if arg == "--help" || arg == "-h" {
        print("""
        ServerMonitor — 轻量低功耗内网服务器资源监控 (macOS)

        用法:
          ServerMonitor                  启动可视化桌面与菜单栏监控程序
          ServerMonitor --once           终端快速采集一次所有服务器状态并退出
          ServerMonitor --config <path>  指定自定义服务器配置文件路径
        """)
        exit(0)
    }
    idx += 1
}

if runOnceCLI {
    let configs = ServerConfigStore.load().filter(\.enabled)
    if configs.isEmpty {
        fputs("未找到服务器配置，请检查 \(ServerConfigStore.defaultConfigURL.path)\n", stderr)
        exit(1)
    }

    let group = DispatchGroup()
    let lock = NSLock()
    var results: [String: Result<ServerSnapshot, Error>] = [:]

    for cfg in configs {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let res = SSHWorker.collectOnce(config: cfg, timeout: 15.0)
            lock.lock()
            results[cfg.id] = res
            lock.unlock()
            group.leave()
        }
    }
    group.wait()
    AskPassHelper.shared.cleanup()

    var hasFailure = false
    for cfg in configs {
        print("============================================================")
        print("\(cfg.name) (\(cfg.username)@\(cfg.host):\(cfg.port))")
        switch results[cfg.id] {
        case .success(let snap):
            let cpuText = snap.cpu.usagePercent.map { String(format: "%.1f%%", $0) } ?? "--"
            print(String(
                format: "  状态: 在线 (%dms) | 主机: %@ | 运行: %@ | CPU: %@ (%d核, 负载 %.2f/%.2f/%.2f)",
                snap.latencyMs, snap.hostname, Formatters.uptime(snap.uptimeSeconds),
                cpuText, snap.cpu.cores, snap.cpu.load1, snap.cpu.load5, snap.cpu.load15
            ))
            print(String(
                format: "  内存: 已用 %@ / %@ (%.1f%%) | 可用: %@",
                Formatters.bytes(snap.memory.usedBytes),
                Formatters.bytes(snap.memory.totalBytes),
                snap.memory.usedPercent,
                Formatters.bytes(snap.memory.availableBytes)
            ))
            if !snap.gpus.isEmpty {
                let freeCnt = snap.gpus.filter(\.isFree).count
                print("  GPU (\(snap.gpus.count) 张, \(freeCnt) 张空闲):")
                for g in snap.gpus {
                    let utilStr = g.utilizationPercent.map { String(format: "%3.0f%%", $0) } ?? " N/A"
                    let tempStr = g.temperatureC.map { "\(Int($0))°C" } ?? "--"
                    let pwrStr = g.powerDrawW.map { "\(Int($0))W" } ?? "--"
                    let tag = g.isFree ? " [空闲]" : ""
                    let procSummary = g.processes.map { "\($0.user):\($0.commandName)(\(Formatters.mib($0.usedMemoryMiB)))" }.joined(separator: ", ")
                    print("    #\(g.index) \(g.shortName)\(tag) | 算力 \(utilStr) | 显存 \(Formatters.mib(g.memoryUsedMiB))/\(Formatters.mib(g.memoryTotalMiB)) (剩 \(Formatters.mib(g.memoryFreeMiB))) | \(tempStr) | \(pwrStr)")
                    if !procSummary.isEmpty {
                        print("       进程: \(procSummary)")
                    }
                }
            }
            print("  硬盘剩余:")
            for d in snap.visibleDisks {
                let warn = d.isCritical ? " [严重不足!]" : (d.isWarning ? " [偏高]" : "")
                print(String(
                    format: "    %-12s 剩 %9s / 总 %9s (已用 %4.0f%%)%@",
                    (d.mountPoint as NSString).utf8String!,
                    (Formatters.bytes(d.availableBytes) as NSString).utf8String!,
                    (Formatters.bytes(d.totalBytes) as NSString).utf8String!,
                    d.usedPercent,
                    warn
                ))
            }
        case .failure(let err):
            hasFailure = true
            print("  状态: 失败 — \(err.localizedDescription)")
        case .none:
            hasFailure = true
            print("  状态: 无返回")
        }
    }
    exit(hasFailure ? 2 : 0)
}

// Normal GUI Application Mode (main.swift runs on main thread)
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate

    // Handle SIGINT/SIGTERM cleanly so SSH child processes are never orphaned
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sigIntSource.setEventHandler { NSApp.terminate(nil) }
    sigIntSource.resume()
    let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    sigTermSource.setEventHandler { NSApp.terminate(nil) }
    sigTermSource.resume()

    app.run()
}
