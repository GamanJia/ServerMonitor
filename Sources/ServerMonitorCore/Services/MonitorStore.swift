import AppKit
import Darwin
import Foundation

public enum RefreshInterval: Int, CaseIterable, Identifiable, Sendable {
    case twoSeconds = 2
    case fiveSeconds = 5
    case tenSeconds = 10
    case thirtySeconds = 30
    case manual = 0

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .twoSeconds: return "2 秒"
        case .fiveSeconds: return "5 秒"
        case .tenSeconds: return "10 秒"
        case .thirtySeconds: return "30 秒"
        case .manual: return "仅手动"
        }
    }

    public var shortLabel: String {
        switch self {
        case .twoSeconds: return "2s"
        case .fiveSeconds: return "5s"
        case .tenSeconds: return "10s"
        case .thirtySeconds: return "30s"
        case .manual: return "手动"
        }
    }
}

public enum UIFontScale: Int, CaseIterable, Identifiable, Sendable {
    case compact = 0
    case comfortable = 1
    case large = 2

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .compact: return "紧凑"
        case .comfortable: return "舒适"
        case .large: return "超大"
        }
    }

    public var factor: Double {
        switch self {
        case .compact: return 0.90
        case .comfortable: return 1.0
        case .large: return 1.15
        }
    }
}

public struct DiskAlertItem: Identifiable, Sendable {
    public var id: String { "\(serverID)-\(disk.mountPoint)" }
    public let serverID: String
    public let serverName: String
    public let disk: DiskMetrics
}

private enum ProcessRequestError: LocalizedError {
    case monitoringPaused
    case serverUnavailable

    var errorDescription: String? {
        switch self {
        case .monitoringPaused: return "监控已暂停。恢复监控后再刷新进程列表。"
        case .serverUnavailable: return "此服务器已停用或已移除。"
        }
    }
}

@MainActor
public final class MonitorStore: ObservableObject {
    @Published public private(set) var servers: [ServerRuntimeState] = []
    @Published public var refreshInterval: RefreshInterval {
        didSet {
            UserDefaults.standard.set(refreshInterval.rawValue, forKey: "sm.refreshInterval")
            rescheduleTimer()
        }
    }
    @Published public var isPaused: Bool = false {
        didSet {
            if isPaused {
                for worker in workers.values {
                    worker.suspend(markPaused: true)
                }
            } else {
                triggerPollAll(forceReconnect: true)
            }
            rescheduleTimer()
        }
    }
    @Published public var pauseWhenHidden: Bool {
        didSet {
            UserDefaults.standard.set(pauseWhenHidden, forKey: "sm.pauseWhenHidden")
            rescheduleTimer()
        }
    }
    @Published public var showSystemDisks: Bool = false
    @Published public var fontScale: UIFontScale {
        didSet {
            UserDefaults.standard.set(fontScale.rawValue, forKey: "sm.fontScale")
        }
    }
    @Published public private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published public private(set) var isSystemAsleep: Bool = false
    @Published public private(set) var isDashboardVisible: Bool = true
    @Published public private(set) var isPopoverVisible: Bool = false
    @Published public private(set) var localMemoryMB: Double = 0
    @Published public private(set) var lastPollAt: Date?

    private var workers: [String: SSHWorker] = [:]
    private let timerQueue = DispatchQueue(label: "sm.scheduler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var pendingSnapshots: [String: ServerSnapshot] = [:]
    private var flushScheduled = false

    public var isUIActive: Bool {
        isDashboardVisible || isPopoverVisible
    }

    public var effectiveIntervalSeconds: TimeInterval? {
        if isPaused || isSystemAsleep { return nil }
        if refreshInterval == .manual { return nil }
        if !isUIActive {
            if pauseWhenHidden { return nil }
            return isLowPowerMode ? 120.0 : 60.0
        }
        let base = TimeInterval(refreshInterval.rawValue)
        return isLowPowerMode ? (base * 2.0) : base
    }

    public var powerStatusDescription: String {
        if isSystemAsleep { return "休眠挂起" }
        if isPaused { return "已暂停 (0 唤醒)" }
        if refreshInterval == .manual { return "手动模式" }
        if !isUIActive {
            if pauseWhenHidden { return "后台暂停" }
            return isLowPowerMode ? "后台低电量 · 120s" : "后台省电 · 60s"
        }
        if isLowPowerMode {
            return "低电量降频 · \(refreshInterval.rawValue * 2)s"
        }
        return "持久长连接 · \(refreshInterval.shortLabel)"
    }

    // MARK: - Cluster Aggregates

    public var enabledServers: [ServerRuntimeState] {
        servers.filter { $0.config.enabled }
    }

    public var onlineCount: Int {
        enabledServers.filter { $0.status.isOnline }.count
    }

    public var totalGPUCount: Int {
        enabledServers.reduce(0) { $0 + ($1.snapshot?.gpus.count ?? 0) }
    }

    public var freeGPUCount: Int {
        enabledServers.reduce(0) { acc, s in
            acc + (s.snapshot?.gpus.filter(\.isFree).count ?? 0)
        }
    }

    public var totalVRAMMiB: Double {
        enabledServers.reduce(0) { acc, s in
            acc + (s.snapshot?.gpus.reduce(0) { $0 + $1.memoryTotalMiB } ?? 0)
        }
    }

    public var usedVRAMMiB: Double {
        enabledServers.reduce(0) { acc, s in
            acc + (s.snapshot?.gpus.reduce(0) { $0 + $1.memoryUsedMiB } ?? 0)
        }
    }

    public var totalRAMBytes: UInt64 {
        enabledServers.reduce(0) { $0 + ($1.snapshot?.memory.totalBytes ?? 0) }
    }

    public var availableRAMBytes: UInt64 {
        enabledServers.reduce(0) { $0 + ($1.snapshot?.memory.availableBytes ?? 0) }
    }

    public var diskAlerts: [DiskAlertItem] {
        var alerts: [DiskAlertItem] = []
        for s in enabledServers {
            guard let snap = s.snapshot else { continue }
            for disk in snap.visibleDisks where disk.isCritical || disk.isWarning {
                alerts.append(DiskAlertItem(serverID: s.id, serverName: s.config.name, disk: disk))
            }
        }
        return alerts.sorted { $0.disk.usedPercent > $1.disk.usedPercent }
    }

    public var criticalDiskCount: Int {
        diskAlerts.filter { $0.disk.isCritical }.count
    }

    public var menuBarSummaryText: String {
        if isPaused { return " 暂停" }
        if totalGPUCount > 0 {
            return " \(freeGPUCount)/\(totalGPUCount)空"
        }
        return " \(onlineCount)/\(enabledServers.count)"
    }

    // MARK: - Lifecycle

    public init() {
        let savedInterval = UserDefaults.standard.object(forKey: "sm.refreshInterval") as? Int
        self.refreshInterval = savedInterval.flatMap(RefreshInterval.init(rawValue:)) ?? .fiveSeconds
        self.pauseWhenHidden = UserDefaults.standard.bool(forKey: "sm.pauseWhenHidden")
        let savedScale = UserDefaults.standard.object(forKey: "sm.fontScale") as? Int
        self.fontScale = savedScale.flatMap(UIFontScale.init(rawValue:)) ?? .comfortable
        let loaded = ServerConfigStore.load()
        self.servers = loaded.map { ServerRuntimeState(config: $0) }
        self.localMemoryMB = Self.measureSelfMemoryMB()
        setupSystemObservers()
    }

    public func start() {
        guard !started else { return }
        started = true
        syncWorkers()
        triggerPollAll(forceReconnect: true)
        rescheduleTimer()
    }

    public func shutdown() {
        timer?.cancel()
        timer = nil
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        observers.removeAll()
        for worker in workers.values {
            worker.stopSync()
        }
        workers.removeAll()
        AskPassHelper.shared.cleanup()
    }

    // MARK: - UI Visibility & Power Management

    public func setDashboardVisible(_ visible: Bool) {
        let wasActive = isUIActive
        isDashboardVisible = visible
        handleUIActivityChange(wasActive: wasActive)
    }

    public func setPopoverVisible(_ visible: Bool) {
        let wasActive = isUIActive
        isPopoverVisible = visible
        handleUIActivityChange(wasActive: wasActive)
    }

    private func handleUIActivityChange(wasActive: Bool) {
        let nowActive = isUIActive
        if wasActive == nowActive { return }
        rescheduleTimer()
        if nowActive && !isPaused && !isSystemAsleep {
            // Instantly refresh when user opens the dashboard/popover after idle period
            let stale = lastPollAt.map { Date().timeIntervalSince($0) > 2.5 } ?? true
            if stale {
                triggerPollAll(forceReconnect: false)
            }
        }
    }

    private func setupSystemObservers() {
        let nc = NotificationCenter.default
        let wsnc = NSWorkspace.shared.notificationCenter

        observers.append(nc.addObserver(
            forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                self.rescheduleTimer()
            }
        })

        observers.append(wsnc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemSleep()
            }
        })

        observers.append(wsnc.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemSleep()
            }
        })

        observers.append(wsnc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWake()
            }
        })

        observers.append(wsnc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWake()
            }
        })
    }

    private func handleSystemSleep() {
        isSystemAsleep = true
        rescheduleTimer()
        for worker in workers.values {
            worker.suspend(markPaused: false)
        }
    }

    private func handleSystemWake() {
        guard isSystemAsleep else { return }
        isSystemAsleep = false
        rescheduleTimer()
        if !isPaused {
            // Brief 1.5s delay to allow Wi-Fi / LAN interface to settle after wake
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, !self.isPaused, !self.isSystemAsleep else { return }
                self.triggerPollAll(forceReconnect: true)
            }
        }
    }

    // MARK: - Polling & Scheduler

    public func refreshNow() {
        triggerPollAll(forceReconnect: true)
    }

    public func refreshServer(id: String) {
        workers[id]?.poll(forceReconnect: true)
    }

    public func fetchProcesses(serverID: String) async throws -> ProcessSnapshot {
        try Task.checkCancellation()
        guard !isPaused, !isSystemAsleep else {
            throw ProcessRequestError.monitoringPaused
        }
        guard servers.contains(where: { $0.id == serverID && $0.config.enabled }),
              let worker = workers[serverID] else {
            throw ProcessRequestError.serverUnavailable
        }
        return try await withCheckedThrowingContinuation { continuation in
            worker.fetchProcesses { result in
                continuation.resume(with: result)
            }
        }
    }

    private func triggerPollAll(forceReconnect: Bool) {
        lastPollAt = Date()
        localMemoryMB = Self.measureSelfMemoryMB()
        for state in servers where state.config.enabled {
            workers[state.id]?.poll(forceReconnect: forceReconnect)
        }
    }

    private func rescheduleTimer() {
        timer?.cancel()
        timer = nil

        guard started, let interval = effectiveIntervalSeconds else { return }

        let newTimer = DispatchSource.makeTimerSource(queue: timerQueue)
        // Generous leeway enables macOS timer coalescing on Efficiency cores
        let leewayMs = max(500, Int(interval * 200))
        newTimer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(leewayMs)
        )
        newTimer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isPaused, !self.isSystemAsleep else { return }
                self.triggerPollAll(forceReconnect: false)
            }
        }
        newTimer.resume()
        self.timer = newTimer
    }

    // MARK: - Server CRUD

    public func addServer(_ config: ServerConfig) {
        servers.append(ServerRuntimeState(config: config))
        persistConfigs()
        syncWorkers()
        if config.enabled && !isPaused {
            workers[config.id]?.poll(forceReconnect: true)
        }
    }

    public func updateServer(_ config: ServerConfig) {
        guard let idx = servers.firstIndex(where: { $0.id == config.id }) else { return }
        servers[idx].config = config
        if !config.enabled {
            servers[idx].status = .paused
        }
        persistConfigs()
        workers[config.id]?.updateConfig(config)
        if config.enabled && !isPaused {
            workers[config.id]?.poll(forceReconnect: true)
        }
    }

    public func deleteServer(id: String) {
        if let worker = workers.removeValue(forKey: id) {
            DispatchQueue.global(qos: .utility).async {
                worker.stopSync()
            }
        }
        servers.removeAll { $0.id == id }
        persistConfigs()
    }

    public func toggleServerEnabled(id: String) {
        guard let idx = servers.firstIndex(where: { $0.id == id }) else { return }
        var cfg = servers[idx].config
        cfg.enabled.toggle()
        updateServer(cfg)
    }

    /// Imports new non-duplicate hosts from ~/.ssh/config and returns how many were added.
    @discardableResult
    public func importFromSSHConfig() -> Int {
        let candidates = ServerConfigStore.loadFromUserSSHConfig()
        let existingKeys = Set(servers.map { "\($0.config.username)@\($0.config.host):\($0.config.port)" })
        var added = 0
        for cfg in candidates {
            let key = "\(cfg.username)@\(cfg.host):\(cfg.port)"
            guard !existingKeys.contains(key) else { continue }
            servers.append(ServerRuntimeState(config: cfg))
            added += 1
        }
        if added > 0 {
            persistConfigs()
            syncWorkers()
            if !isPaused {
                triggerPollAll(forceReconnect: true)
            }
        }
        return added
    }

    private func persistConfigs() {
        do {
            try ServerConfigStore.save(servers.map(\.config))
        } catch {
            NSLog("ServerMonitor: Failed to persist server configs: \(error)")
        }
    }

    private func syncWorkers() {
        let activeIDs = Set(servers.map(\.id))
        for (id, worker) in workers where !activeIDs.contains(id) {
            workers.removeValue(forKey: id)
            DispatchQueue.global(qos: .utility).async {
                worker.stopSync()
            }
        }

        for state in servers {
            if let existing = workers[state.id] {
                existing.updateConfig(state.config)
            } else {
                let worker = SSHWorker(config: state.config)
                worker.onSnapshot = { [weak self] serverID, snapshot in
                    Task { @MainActor [weak self] in
                        self?.enqueueSnapshot(serverID: serverID, snapshot: snapshot)
                    }
                }
                worker.onStatus = { [weak self] serverID, status, err in
                    Task { @MainActor [weak self] in
                        guard let self, let idx = self.servers.firstIndex(where: { $0.id == serverID }) else { return }
                        if self.servers[idx].status != status || self.servers[idx].lastError != err {
                            self.servers[idx].status = status
                            if let err {
                                self.servers[idx].lastError = err
                            }
                        }
                    }
                }
                workers[state.id] = worker
            }
        }
    }

    /// Coalesces snapshot arrivals across servers into a single UI update pass (~3x fewer SwiftUI redraws).
    private func enqueueSnapshot(serverID: String, snapshot: ServerSnapshot) {
        pendingSnapshots[serverID] = snapshot
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            self?.flushPendingSnapshots()
        }
    }

    private func flushPendingSnapshots() {
        flushScheduled = false
        guard !pendingSnapshots.isEmpty else { return }
        let batch = pendingSnapshots
        pendingSnapshots.removeAll(keepingCapacity: true)
        var updated = servers
        var changed = false
        for (serverID, snap) in batch {
            if let idx = updated.firstIndex(where: { $0.id == serverID }) {
                updated[idx].record(snap)
                changed = true
            }
        }
        if changed {
            servers = updated
        }
    }

    /// Reads this app's physical memory footprint (same metric shown in Activity Monitor).
    public static func measureSelfMemoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        if kr == KERN_SUCCESS {
            return Double(info.phys_footprint) / 1_048_576.0
        }
        return 0
    }
}
