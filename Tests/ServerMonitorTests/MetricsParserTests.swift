import Foundation
import XCTest
@testable import ServerMonitorCore

final class MetricsParserTests: XCTestCase {
    func testParseFullMultiGPUSnapshotWithProcessesAndDisks() throws {
        let sample = """
        <<<SM_BEGIN>>>
        HOST:gpu-rack-01
        CPUSTAT0:cpu  18275688728 55777705 515065605 33986038692 8587964 0 4592808 1445713881 0 0
        CPUSTAT:cpu  18275688964 55777705 515065658 33986040829 8587964 0 4592808 1445713903 0 0
        LOAD:11.89 15.29 26.99 14/26139 2672792
        UPTIME:5521978.22 339860408.76
        NPROC:96
        MEM:MemTotal 1056470412
        MEM:MemFree 25914432
        MEM:MemAvailable 583426332
        MEM:Buffers 994176
        MEM:Cached 542686328
        MEM:SwapTotal 2097148
        MEM:SwapFree 120
        <<<SM_GPU>>>
        0, GPU-AAA, NVIDIA L40, 0, 0, 20093, 46068, 34, 83.53, 300.00
        1, GPU-BBB, NVIDIA L40, 98, 57, 37437, 46068, 56, 297.07, 300.00
        4, GPU-EEE, NVIDIA L40, 0, 0, 21, 46068, 33, [N/A], 300.00
        <<<SM_GPROC>>>
        GPU-AAA, 3032128, 20072, /usr/local/anaconda3/envs/eval_env/bin/python
        GPU-BBB, 2525691, 37410, /data2/workspace/project/.venvs/train_env/bin/python
        <<<SM_PUSER>>>
        2525691 alice
        3032128 bob
        <<<SM_DISK>>>
        /dev/sda2|469800992768|261276196864|184585019392|59%|/
        /dev/nvme0n1p1|1889088135168|1488657018880|304395223040|84%|/data2
        /dev/sda1|535801856|6377472|529424384|2%|/boot/efi
        /dev/nvme3n1|983351140352|906534105088|26790014976|98%|/data_fast
        <<<SM_END>>>
        """.components(separatedBy: .newlines)

        let snap = try XCTUnwrap(MetricsParser.parse(frameLines: sample, previousCPU: nil, latencyMs: 215))
        XCTAssertEqual(snap.hostname, "gpu-rack-01")
        XCTAssertEqual(snap.latencyMs, 215)
        XCTAssertEqual(snap.cpu.cores, 96)
        XCTAssertEqual(snap.cpu.load1, 11.89, accuracy: 0.001)

        // (236 + 53 + 22) / (236 + 53 + 2137 + 22) = 311 / 2448 = 12.704%
        let cpuPct = try XCTUnwrap(snap.cpu.usagePercent)
        XCTAssertEqual(cpuPct, 12.704, accuracy: 0.05)

        XCTAssertEqual(snap.memory.totalBytes, 1056470412 * 1024)
        XCTAssertEqual(snap.memory.availableBytes, 583426332 * 1024)
        XCTAssertEqual(snap.memory.usedPercent, 44.78, accuracy: 0.1)

        XCTAssertEqual(snap.gpus.count, 3)
        XCTAssertEqual(snap.gpus[0].processes.first?.user, "bob")
        XCTAssertEqual(snap.gpus[0].processes.first?.commandName, "eval_env/python")
        XCTAssertEqual(snap.gpus[1].processes.first?.user, "alice")
        XCTAssertEqual(snap.gpus[1].processes.first?.commandName, "train_env/python")

        // GPU 4 has [N/A] powerDraw and is free
        XCTAssertNil(snap.gpus[2].powerDrawW)
        XCTAssertTrue(snap.gpus[2].isFree)
        XCTAssertFalse(snap.gpus[1].isFree)

        // Disk filtering & sorting (/ first, /boot/efi excluded from visibleDisks)
        XCTAssertEqual(snap.disks.count, 4)
        XCTAssertEqual(snap.visibleDisks.count, 3)
        XCTAssertEqual(snap.visibleDisks.first?.mountPoint, "/")
        let fastDisk = try XCTUnwrap(snap.visibleDisks.first { $0.mountPoint == "/data_fast" })
        XCTAssertTrue(fastDisk.isCritical)
        XCTAssertEqual(fastDisk.availableBytes, 26790014976)
    }

    func testParseCPULessFirstSampleUsesPreviousJiffies() throws {
        let prev = CPUJiffies(total: 1000, idle: 800)
        let lines = [
            "<<<SM_BEGIN>>>",
            "HOST:cpu-only",
            "CPUSTAT:cpu 250 0 100 1150 0 0 0 0",
            "NPROC:8",
            "MEM:MemTotal 16777216",
            "MEM:MemAvailable 8388608",
            "<<<SM_GPU>>>",
            "<<<SM_GPROC>>>",
            "<<<SM_PUSER>>>",
            "<<<SM_DISK>>>",
            "/dev/sda1|100000000000|40000000000|60000000000|40%|/",
            "<<<SM_END>>>"
        ]
        // total=1500, idle=1150 -> deltaTotal=500, deltaIdle=350 -> busy=150 -> 30%
        let snap = try XCTUnwrap(MetricsParser.parse(frameLines: lines, previousCPU: prev, latencyMs: 42))
        XCTAssertEqual(snap.gpus.count, 0)
        XCTAssertEqual(try XCTUnwrap(snap.cpu.usagePercent), 30.0, accuracy: 0.01)
        XCTAssertEqual(snap.memory.usedPercent, 50.0, accuracy: 0.01)
    }

    func testFriendlyProcessNameAndRingBuffer() {
        XCTAssertEqual(
            MetricsParser.friendlyProcessName(from: "/data1/workspace/training/.venv/bin/python"),
            "training/python"
        )
        XCTAssertEqual(
            MetricsParser.friendlyProcessName(from: "VLLM::EngineCore"),
            "VLLM::EngineCore"
        )
        XCTAssertEqual(
            MetricsParser.friendlyProcessName(from: "python"),
            "python"
        )

        var ring = MetricRingBuffer(capacity: 3)
        ring.append(10)
        ring.append(20)
        ring.append(30)
        ring.append(40)
        XCTAssertEqual(ring.values, [20, 30, 40])
    }

    func testParseSSHConfigImportsCleanlyAndSkipsWildcardsAndGitHosts() {
        let sampleSSH = """
        # Commented host
        # Host ignored
        Host *
            ServerAliveInterval 60

        Host github.com
            HostName github.com
            User git

        Host lab-a40
            HostName 192.168.1.10
            User alice
            Port 2222
            IdentityFile ~/.ssh/id_ed25519

        Host lab-l40
            HostName 192.168.1.11
            User bob
        """

        let imported = ServerConfigStore.parseSSHConfig(content: sampleSSH)
        XCTAssertEqual(imported.count, 2)
        XCTAssertEqual(imported[0].name, "lab-a40")
        XCTAssertEqual(imported[0].host, "192.168.1.10")
        XCTAssertEqual(imported[0].username, "alice")
        XCTAssertEqual(imported[0].port, 2222)
        XCTAssertEqual(imported[0].identityFile, "~/.ssh/id_ed25519")
        XCTAssertEqual(imported[1].name, "lab-l40")
        XCTAssertEqual(imported[1].port, 22)
    }
}
