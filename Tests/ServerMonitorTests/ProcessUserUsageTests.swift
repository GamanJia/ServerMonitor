import XCTest
@testable import ServerMonitorCore

final class ProcessUserUsageTests: XCTestCase {
    func testHostSummaryCountsEachProcessOnceAndMarksPartialUsage() throws {
        let snapshot = try makeSnapshot()
        let groups = ProcessUserUsage.summarize(
            snapshot.processes, gpuDataAvailable: snapshot.gpuDataAvailable, gpuIndex: nil
        )
        XCTAssertEqual(Set(groups.map(\.user)), Set(["alice", "bob", "carol"]))

        let alice = try XCTUnwrap(groups.first { $0.user == "alice" })
        XCTAssertEqual(alice.processCount, 4)
        XCTAssertEqual(alice.cpuPercent, 170)
        XCTAssertTrue(alice.isCPUIncomplete)
        XCTAssertEqual(alice.residentMemoryBytes, 7_680 * 1_024)
        XCTAssertEqual(alice.gpuMemoryBytes, 768 * 1_048_576)
        XCTAssertTrue(alice.isGPUMemoryIncomplete)

        let bob = try XCTUnwrap(groups.first { $0.user == "bob" })
        XCTAssertNil(bob.gpuMemoryBytes)
        XCTAssertTrue(bob.isGPUMemoryIncomplete)

        let carol = try XCTUnwrap(groups.first { $0.user == "carol" })
        XCTAssertEqual(carol.cpuPercent, 0)
        XCTAssertFalse(carol.isCPUIncomplete)
        XCTAssertEqual(carol.gpuMemoryBytes, 0)
        XCTAssertFalse(carol.isGPUMemoryIncomplete)
    }

    func testGPUZeroSummaryIncludesOnlyItsProcessesAndTheirDeviceMemory() throws {
        let snapshot = try makeSnapshot()
        let groups = ProcessUserUsage.summarize(
            snapshot.processes, gpuDataAvailable: snapshot.gpuDataAvailable, gpuIndex: 0
        )
        XCTAssertEqual(groups.map(\.user), ["alice"])
        let alice = try XCTUnwrap(groups.first)
        XCTAssertEqual(alice.processCount, 2)
        XCTAssertEqual(alice.cpuPercent, 120)
        XCTAssertTrue(alice.isCPUIncomplete)
        XCTAssertEqual(alice.residentMemoryBytes, 3_072 * 1_024)
        XCTAssertEqual(alice.gpuMemoryBytes, 128 * 1_048_576)
        XCTAssertTrue(alice.isGPUMemoryIncomplete)
    }

    func testUnavailableGPUDataStaysUnknownInsteadOfZero() throws {
        let snapshot = try makeSnapshot(gpuDataAvailable: false)
        let groups = ProcessUserUsage.summarize(
            snapshot.processes, gpuDataAvailable: snapshot.gpuDataAvailable, gpuIndex: nil
        )
        XCTAssertEqual(groups.count, 3)
        XCTAssertTrue(groups.allSatisfy { $0.gpuMemoryBytes == nil })
    }

    private func makeSnapshot(gpuDataAvailable: Bool = true) throws -> ProcessSnapshot {
        var lines = [
            "<<<SM_PROCESS_BEGIN>>>",
            "MEMTOTAL:8192",
            "PROC:100\talice\t120\t1024\tpython",
            "PROC:101\talice\t-\t2048\tpython",
            "PROC:102\talice\t30\t4096\tpython",
            "PROC:103\talice\t20\t512\tbash",
            "PROC:200\tbob\t5\t128\tworker",
            "PROC:300\tcarol\t0\t256\tsshd",
            "RESULT:ok",
            "GPU:0, GPU-ZERO",
            "GPU:1, GPU-ONE",
            "VRAM:GPU-ZERO, 100, 128",
            "VRAM:GPU-ONE, 100, 384",
            "VRAM:GPU-ZERO, 101, [N/A]",
            "VRAM:GPU-ONE, 102, 256",
            "VRAM:GPU-ONE, 200, [N/A]"
        ]
        if gpuDataAvailable {
            lines.append("GPUOK")
        }
        lines.append("<<<SM_END>>>")
        return try ProcessProbe.parse(lines, collectedAt: .now).get()
    }
}
