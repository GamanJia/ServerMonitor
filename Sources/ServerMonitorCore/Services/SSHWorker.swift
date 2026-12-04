import Foundation

/// Manages a single ephemeral 0700 SSH_ASKPASS helper script (containing NO secrets).
/// Passwords are passed strictly via per-process environment variables and never written to disk.
public final class AskPassHelper: @unchecked Sendable {
    public static let shared = AskPassHelper()

    private let lock = NSLock()
    private var scriptURL: URL?
    private var dirURL: URL?

    private init() {}

    public func ensureScriptPath() -> String? {
        lock.lock()
        defer { lock.unlock() }

        if let existing = scriptURL, FileManager.default.isExecutableFile(atPath: existing.path) {
            return existing.path
        }

        let fm = FileManager.default
        let baseDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ServerMonitor-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

        do {
            try fm.createDirectory(at: baseDir, withIntermediateDirectories: true, attributes: [
                .posixPermissions: 0o700
            ])
            let script = baseDir.appendingPathComponent("askpass.sh")
            let body = "#!/bin/sh\nprintf '%s\\n' \"$SERVER_MONITOR_SSH_PASS\"\n"
            try body.write(to: script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            self.dirURL = baseDir
            self.scriptURL = script
            return script.path
        } catch {
            return nil
        }
    }

    public func cleanup() {
        lock.lock()
        defer { lock.unlock() }
        if let dir = dirURL {
            try? FileManager.default.removeItem(at: dir)
        }
        dirURL = nil
        scriptURL = nil
    }
}

/// Persistent single-connection SSH telemetry collector for one server.
/// Uses ONE long-lived `ssh` process per server with an idle `read`-blocked remote shell loop,
/// eliminating repeated SSH handshakes and per-poll local process forks for minimal CPU & battery impact.
public final class SSHWorker: @unchecked Sendable {
    static let remoteProbeScript = #"""
sh -c '
while IFS= read -r cmd; do
  [ "$cmd" = "quit" ] && exit 0
  if [ "$cmd" = "processes" ]; then
    \#(ProcessProbe.script.replacingOccurrences(of: "'", with: "'\\''"))
    continue
  fi
  printf "<<<SM_BEGIN>>>\n"
  printf "HOST:%s\n" "$(hostname 2>/dev/null || echo unknown)"
  if [ "$cmd" = "init" ]; then
    printf "CPUSTAT0:%s\n" "$(head -n 1 /proc/stat 2>/dev/null)"
    sleep 0.25
  fi
  printf "CPUSTAT:%s\n" "$(head -n 1 /proc/stat 2>/dev/null)"
  printf "LOAD:%s\n" "$(cat /proc/loadavg 2>/dev/null)"
  printf "UPTIME:%s\n" "$(cat /proc/uptime 2>/dev/null)"
  printf "NPROC:%s\n" "$(nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo)"
  awk "/^(MemTotal|MemAvailable|MemFree|Buffers|Cached|SwapTotal|SwapFree):/{gsub(/:/,\"\",\$1); printf \"MEM:%s %s\n\", \$1, \$2}" /proc/meminfo 2>/dev/null
  printf "<<<SM_GPU>>>\n"
  if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi --query-gpu=index,uuid,name,utilization.gpu,utilization.memory,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits 2>/dev/null
    printf "<<<SM_GPROC>>>\n"
    gprocs=$(nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory,process_name --format=csv,noheader,nounits 2>/dev/null)
    if [ -n "$gprocs" ]; then
      printf "%s\n" "$gprocs"
      pids=$(printf "%s\n" "$gprocs" | awk -F"," "{gsub(/ /, \"\", \$2); if (\$2 ~ /^[0-9]+$/) print \$2}" | sort -u | paste -sd, -)
      printf "<<<SM_PUSER>>>\n"
      if [ -n "$pids" ]; then
        ps -o pid=,user= -p "$pids" 2>/dev/null
      fi
    else
      printf "<<<SM_PUSER>>>\n"
    fi
  else
    printf "<<<SM_GPROC>>>\n<<<SM_PUSER>>>\n"
  fi
  printf "<<<SM_DISK>>>\n"
  df -B1 -P -l -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs -x tracefs 2>/dev/null | awk "NR>1 {m=\$6; for(i=7;i<=NF;i++) m=m\" \"\$i; print \$1\"|\"\$2\"|\"\$3\"|\"\$4\"|\"\$5\"|\"m}"
  printf "<<<SM_END>>>\n"
done
'
"""#

    private enum Command: String {
        case initialize = "init"
        case poll
        case processes
    }

    private struct ProcessRequest {
        let id = UUID()
        var completions: [@Sendable (Result<ProcessSnapshot, Error>) -> Void]
    }

    private let stateQueue: DispatchQueue
    private let stdoutQueue: DispatchQueue
    private let stderrQueue: DispatchQueue

    private(set) var config: ServerConfig
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?

    private var isStopped = false
    private var isSuspended = false
    private var inFlightStartedAt: Date?
    private var inFlightCommand: Command?
    private var processRequest: ProcessRequest?
    private var previousCPU: CPUJiffies?
    private var stderrBuffer = ""
    private var reconnectAttempts = 0
    private var backoffUntil: Date = .distantPast
    private var sessionGeneration: UInt64 = 0

    var onSnapshot: ((String, ServerSnapshot) -> Void)?
    var onStatus: ((String, ConnectionStatus, String?) -> Void)?

    init(config: ServerConfig) {
        self.config = config
        self.stateQueue = DispatchQueue(label: "sm.worker.state.\(config.id)", qos: .utility)
        self.stdoutQueue = DispatchQueue(label: "sm.worker.stdout.\(config.id)", qos: .utility)
        self.stderrQueue = DispatchQueue(label: "sm.worker.stderr.\(config.id)", qos: .utility)
    }

    func updateConfig(_ newConfig: ServerConfig) {
        stateQueue.async { [weak self] in
            guard let self else { return }
            let changedConnection = self.config.host != newConfig.host ||
                self.config.port != newConfig.port ||
                self.config.username != newConfig.username ||
                self.config.authMethod != newConfig.authMethod ||
                self.config.password != newConfig.password ||
                self.config.identityFile != newConfig.identityFile
            self.config = newConfig
            if !newConfig.enabled {
                self.teardownLocked(sendQuit: true, processError: .paused)
                self.emitStatus(.paused, error: nil)
            } else if changedConnection {
                self.reconnectAttempts = 0
                self.backoffUntil = .distantPast
                self.teardownLocked(sendQuit: true)
            }
        }
    }

    /// Triggers one lightweight telemetry sample over the persistent SSH connection,
    /// connecting (or reconnecting with backoff) if needed.
    func poll(forceReconnect: Bool = false) {
        stateQueue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            guard self.config.enabled else {
                self.emitStatus(.paused, error: nil)
                return
            }
            if self.isSuspended && !forceReconnect {
                return
            }
            self.isSuspended = false

            if forceReconnect {
                self.reconnectAttempts = 0
                self.backoffUntil = .distantPast
            }

            if let proc = self.process, proc.isRunning {
                // Watchdog: detect hung TCP session (> 15s waiting for reply)
                if let started = self.inFlightStartedAt {
                    let elapsed = Date().timeIntervalSince(started)
                    if elapsed > 15.0 {
                        self.teardownLocked(sendQuit: false, processError: .timedOut)
                        self.scheduleBackoffLocked(reason: "连接超时，正在重试")
                        if forceReconnect {
                            self.connectAndTriggerLocked(command: .initialize)
                        }
                    }
                    return
                }
                self.sendCommandLocked(.poll)
            } else {
                let now = Date()
                if !forceReconnect && now < self.backoffUntil {
                    return
                }
                self.connectAndTriggerLocked(command: .initialize)
            }
        }
    }

    /// Samples the process list only when requested, using the same SSH session as the dashboard.
    func fetchProcesses(completion: @escaping @Sendable (Result<ProcessSnapshot, Error>) -> Void) {
        stateQueue.async { [self] in
            guard !isStopped else {
                completion(.failure(ProcessProbeError.connectionClosed))
                return
            }
            guard config.enabled, !isSuspended else {
                completion(.failure(ProcessProbeError.paused))
                return
            }
            if processRequest != nil {
                processRequest?.completions.append(completion)
                return
            }

            let request = ProcessRequest(completions: [completion])
            processRequest = request
            stateQueue.asyncAfter(deadline: .now() + 15) { [weak self, id = request.id] in
                guard let self, self.processRequest?.id == id else { return }
                self.teardownLocked(sendQuit: false, processError: .timedOut)
                self.scheduleBackoffLocked(reason: "连接超时，正在重试")
            }

            if process?.isRunning == true {
                if inFlightCommand == nil {
                    sendCommandLocked(.processes)
                }
            } else {
                connectAndTriggerLocked(command: .processes)
            }
        }
    }

    /// Gracefully suspends the SSH connection (used on system sleep or pause).
    func suspend(markPaused: Bool) {
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.isSuspended = true
            self.teardownLocked(sendQuit: true, processError: .paused)
            if markPaused {
                self.emitStatus(.paused, error: nil)
            }
        }
    }

    /// Permanently stops the worker and cleans up child process synchronously when shutting down.
    func stopSync() {
        stateQueue.sync {
            self.isStopped = true
            self.isSuspended = true
            self.teardownLocked(sendQuit: true)
        }
    }

    /// One-shot synchronous collection for CLI `--once` mode.
    public static func collectOnce(config: ServerConfig, timeout: TimeInterval = 15.0) -> Result<ServerSnapshot, Error> {
        let worker = SSHWorker(config: config)
        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var result: Result<ServerSnapshot, Error>?

        worker.onSnapshot = { _, snap in
            lock.lock()
            if result == nil {
                result = .success(snap)
                sem.signal()
            }
            lock.unlock()
        }
        worker.onStatus = { _, status, err in
            switch status {
            case .offline(let msg), .reconnecting(_, let msg):
                lock.lock()
                if result == nil {
                    let text = err ?? msg
                    result = .failure(NSError(domain: "SSHWorker", code: 1, userInfo: [NSLocalizedDescriptionKey: text]))
                    sem.signal()
                }
                lock.unlock()
            default:
                break
            }
        }

        worker.poll(forceReconnect: true)
        let waitRes = sem.wait(timeout: .now() + timeout)
        worker.stopSync()

        if waitRes == .timedOut {
            return .failure(NSError(domain: "SSHWorker", code: 2, userInfo: [NSLocalizedDescriptionKey: "连接超时 (\(Int(timeout))s)"]))
        }
        return result ?? .failure(NSError(domain: "SSHWorker", code: 3, userInfo: [NSLocalizedDescriptionKey: "未知错误"]))
    }

    // MARK: - Internal (stateQueue only)

    private func connectAndTriggerLocked(command: Command) {
        teardownLocked(sendQuit: false, processError: nil)
        sessionGeneration &+= 1
        let gen = sessionGeneration
        stderrBuffer = ""
        previousCPU = nil

        emitStatus(.connecting, error: nil)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")

        var args: [String] = [
            "-T",
            "-o", "ConnectTimeout=8",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ServerAliveInterval=20",
            "-o", "ServerAliveCountMax=2",
            "-o", "Compression=no",
            "-p", "\(config.port)"
        ]

        var env = ProcessInfo.processInfo.environment
        if config.authMethod == .password, let password = config.password, !password.isEmpty {
            if let askpass = AskPassHelper.shared.ensureScriptPath() {
                env["SSH_ASKPASS"] = askpass
                env["SSH_ASKPASS_REQUIRE"] = "force"
                env["DISPLAY"] = ":0"
                env["SERVER_MONITOR_SSH_PASS"] = password
            }
            args += [
                "-o", "NumberOfPasswordPrompts=1",
                "-o", "PreferredAuthentications=publickey,password,keyboard-interactive"
            ]
        } else {
            args += ["-o", "BatchMode=yes"]
            if let keyPath = config.identityFile, !keyPath.isEmpty {
                let expanded = NSString(string: keyPath).expandingTildeInPath
                args += ["-i", expanded]
            }
        }

        args += ["\(config.username)@\(config.host)", Self.remoteProbeScript]
        proc.arguments = args
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        self.process = proc
        self.stdinPipe = inPipe
        self.stdoutPipe = outPipe
        self.stderrPipe = errPipe

        proc.terminationHandler = { [weak self] terminatedProc in
            guard let self else { return }
            self.stateQueue.async {
                guard self.sessionGeneration == gen else { return }
                self.process = nil
                self.stdinPipe = nil
                self.stdoutPipe = nil
                self.stderrPipe = nil
                self.inFlightStartedAt = nil
                self.inFlightCommand = nil

                if self.isStopped || self.isSuspended || !self.config.enabled {
                    self.finishProcessRequestLocked(.failure(ProcessProbeError.connectionClosed))
                    return
                }
                let reason = self.cleanErrorMessage(from: self.stderrBuffer, status: terminatedProc.terminationStatus)
                self.finishProcessRequestLocked(.failure(ProcessProbeError.transport(reason)))
                self.scheduleBackoffLocked(reason: reason)
            }
        }

        do {
            try proc.run()
        } catch {
            self.process = nil
            self.stdinPipe = nil
            self.stdoutPipe = nil
            self.stderrPipe = nil
            let reason = "启动 SSH 失败: \(error.localizedDescription)"
            finishProcessRequestLocked(.failure(ProcessProbeError.transport(reason)))
            scheduleBackoffLocked(reason: reason)
            return
        }

        startStdoutReader(pipe: outPipe, generation: gen)
        startStderrReader(pipe: errPipe, generation: gen)
        sendCommandLocked(command)
    }

    private func sendCommandLocked(_ command: Command) {
        guard let inHandle = stdinPipe?.fileHandleForWriting else { return }
        let payload = Data("\(command.rawValue)\n".utf8)
        inFlightStartedAt = Date()
        inFlightCommand = command
        do {
            try inHandle.write(contentsOf: payload)
        } catch {
            let reason = "SSH 管道写入失败"
            teardownLocked(sendQuit: false, processError: .transport(reason))
            scheduleBackoffLocked(reason: reason)
        }
    }

    private func startStdoutReader(pipe: Pipe, generation: UInt64) {
        stdoutQueue.async { [weak self] in
            let handle = pipe.fileHandleForReading
            let fd = handle.fileDescriptor
            defer { try? handle.close() }
            var chunk = [UInt8](repeating: 0, count: 4096)
            var pending = Data()
            var inFrame = false
            var discardLine = false
            var frameBytes = 0
            var frameLines: [String] = []

            while true {
                let n = Darwin.read(fd, &chunk, chunk.count)
                if n <= 0 {
                    break
                }
                pending.append(contentsOf: chunk[0..<n])

                while let nlIndex = pending.firstIndex(of: 0x0A) {
                    let lineData = pending.subdata(in: pending.startIndex..<nlIndex)
                    pending.removeSubrange(pending.startIndex...nlIndex)
                    if discardLine || lineData.count > 65_536 {
                        discardLine = false
                        inFrame = false
                        frameLines.removeAll(keepingCapacity: true)
                        continue
                    }
                    let line = String(decoding: lineData, as: UTF8.self)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))

                    if line == MetricsParser.beginMarker || line == ProcessProbe.beginMarker {
                        inFrame = true
                        frameBytes = lineData.count
                        frameLines.removeAll(keepingCapacity: true)
                        frameLines.append(line)
                    } else if inFrame {
                        frameBytes += lineData.count + 1
                        if frameBytes > 4_000_000 || frameLines.count >= 25_000 {
                            inFrame = false
                            frameLines.removeAll(keepingCapacity: true)
                            continue
                        }
                        frameLines.append(line)
                        if line == MetricsParser.endMarker {
                            inFrame = false
                            let completedLines = frameLines
                            frameLines.removeAll(keepingCapacity: true)
                            self?.handleFrame(completedLines, generation: generation)
                        }
                    }
                }
                if pending.count > 65_536 {
                    discardLine = true
                    pending.removeAll(keepingCapacity: true)
                    inFrame = false
                    frameLines.removeAll(keepingCapacity: true)
                }
            }
        }
    }

    private func startStderrReader(pipe: Pipe, generation: UInt64) {
        stderrQueue.async { [weak self] in
            let handle = pipe.fileHandleForReading
            let fd = handle.fileDescriptor
            defer { try? handle.close() }
            var chunk = [UInt8](repeating: 0, count: 1024)
            while true {
                let n = Darwin.read(fd, &chunk, chunk.count)
                if n <= 0 { break }
                let text = String(decoding: chunk[0..<n], as: UTF8.self)
                self?.stateQueue.async {
                    guard let self, self.sessionGeneration == generation else { return }
                    self.stderrBuffer += text
                    if self.stderrBuffer.count > 2048 {
                        self.stderrBuffer = String(self.stderrBuffer.suffix(2048))
                    }
                }
            }
        }
    }

    private func handleFrame(_ lines: [String], generation: UInt64) {
        stateQueue.async { [weak self] in
            guard let self, self.sessionGeneration == generation, !self.isStopped,
                  let command = self.inFlightCommand else { return }
            let isProcessFrame = lines.first == ProcessProbe.beginMarker
            guard isProcessFrame == (command == .processes) else { return }
            let now = Date()
            let latencyMs: Int
            if let started = self.inFlightStartedAt {
                latencyMs = max(1, Int(now.timeIntervalSince(started) * 1000.0))
            } else {
                latencyMs = 0
            }
            self.inFlightStartedAt = nil
            self.inFlightCommand = nil

            if isProcessFrame {
                self.finishProcessRequestLocked(ProcessProbe.parse(lines, collectedAt: now))
                self.reconnectAttempts = 0
                self.backoffUntil = .distantPast
                if self.previousCPU == nil {
                    self.sendCommandLocked(.initialize)
                }
                return
            }

            if let snapshot = MetricsParser.parse(
                frameLines: lines,
                previousCPU: self.previousCPU,
                latencyMs: latencyMs,
                collectedAt: now
            ) {
                self.previousCPU = snapshot.cpu.rawJiffies
                self.reconnectAttempts = 0
                self.backoffUntil = .distantPast
                self.onSnapshot?(self.config.id, snapshot)
            }

            if self.processRequest != nil {
                self.sendCommandLocked(.processes)
            }
        }
    }

    private func finishProcessRequestLocked(_ result: Result<ProcessSnapshot, Error>) {
        guard let request = processRequest else { return }
        processRequest = nil
        for completion in request.completions {
            completion(result)
        }
    }

    private func scheduleBackoffLocked(reason: String) {
        reconnectAttempts += 1
        let delay = min(60.0, 3.0 * pow(2.0, Double(max(0, reconnectAttempts - 1))))
        backoffUntil = Date().addingTimeInterval(delay)
        if reconnectAttempts <= 3 {
            emitStatus(.reconnecting(attempt: reconnectAttempts, error: reason), error: reason)
        } else {
            emitStatus(.offline(error: reason), error: reason)
        }
    }

    private func teardownLocked(sendQuit: Bool, processError: ProcessProbeError? = .connectionClosed) {
        sessionGeneration &+= 1
        inFlightStartedAt = nil
        inFlightCommand = nil
        if let processError {
            finishProcessRequestLocked(.failure(processError))
        }

        if let inPipe = stdinPipe {
            if sendQuit {
                try? inPipe.fileHandleForWriting.write(contentsOf: Data("quit\n".utf8))
            }
            try? inPipe.fileHandleForWriting.close()
        }
        stdinPipe = nil

        if let proc = process {
            if proc.isRunning {
                proc.terminate()
                // Give a brief grace period for clean exit when shutting down
                let deadline = Date().addingTimeInterval(0.3)
                while proc.isRunning && Date() < deadline {
                    usleep(10_000)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }
        process = nil
        stdoutPipe = nil
        stderrPipe = nil
    }

    private func emitStatus(_ status: ConnectionStatus, error: String?) {
        onStatus?(config.id, status, error)
    }

    private func cleanErrorMessage(from stderr: String, status: Int32) -> String {
        let usefulLines = stderr
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty &&
                !line.hasPrefix("**") &&
                !line.hasPrefix("Warning: Permanently added") &&
                !line.contains("post-quantum")
            }

        if let last = usefulLines.last {
            if last.localizedCaseInsensitiveContains("Permission denied") {
                return "认证失败 (用户名/密码或密钥无效)"
            }
            if last.localizedCaseInsensitiveContains("Connection refused") {
                return "连接被拒绝 (SSH 端口不可达)"
            }
            if last.localizedCaseInsensitiveContains("Operation timed out") ||
               last.localizedCaseInsensitiveContains("Connection timed out") {
                return "连接超时 (检查内网/VPN)"
            }
            if last.localizedCaseInsensitiveContains("No route to host") ||
               last.localizedCaseInsensitiveContains("Network is unreachable") {
                return "网络不可达 (检查内网连接)"
            }
            return last
        }
        return status == 0 ? "连接已断开" : "SSH 退出 (代码 \(status))"
    }
}
