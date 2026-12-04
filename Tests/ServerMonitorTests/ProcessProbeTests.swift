import Foundation
import XCTest
@testable import ServerMonitorCore

final class ProcessProbeTests: XCTestCase {
    func testProcessRowsPreserveNamesAndMulticoreUsage() throws {
        let sample = [
            "<<<SM_PROCESS_BEGIN>>>",
            "MEMTOTAL:8192000",
            "TRUNCATED:1",
            "PROC:1532\tlong-research-account\t217.39\t819200\ttrain worker",
            "PROC:12\troot\t-\t0\tkworker/u16:0",
            "PROC:99\t10004\t0\t125\t数据",
            "PROC:99\tduplicate\t100\t400\tpython",
            "PROC:63\tinvalid\t12\t18446744073709551615\tinvalid",
            "RESULT:ok",
            "<<<SM_END>>>"
        ]

        let date = Date(timeIntervalSince1970: 100)
        let snapshot = try ProcessProbe.parse(sample, collectedAt: date).get()
        XCTAssertEqual(snapshot.collectedAt, date)
        XCTAssertTrue(snapshot.isTruncated)
        XCTAssertFalse(snapshot.gpuDataAvailable)
        XCTAssertEqual(snapshot.processes.map(\.pid), [1532, 12, 99])
        let first = try XCTUnwrap(snapshot.processes.first)
        XCTAssertEqual(first.user, "long-research-account")
        XCTAssertEqual(first.name, "train worker")
        XCTAssertEqual(first.cpuPercent, 217.39)
        XCTAssertEqual(first.memoryPercent, 10, accuracy: 0.001)
        XCTAssertEqual(first.residentMemoryBytes, 838_860_800)
        XCTAssertNil(first.taskName)
        XCTAssertNil(first.elapsedSeconds)
        XCTAssertNil(first.stateCode)
        XCTAssertNil(first.startTimeTicks)
        XCTAssertNil(snapshot.processes[1].cpuPercent)
        XCTAssertEqual(snapshot.processes[2].name, "数据")
        XCTAssertEqual(snapshot.processes[2].user, "10004")
        XCTAssertEqual(snapshot.processes[2].cpuPercent, 0)
    }

    func testReadsProcessDetailsWithoutRequiringEveryField() throws {
        let sample = [
            "<<<SM_PROCESS_BEGIN>>>",
            "MEMTOTAL:20480",
            "PROC:200\talice\t12.8\t1423\tpython3\tR\t3601\t827364\t训练 模型.py",
            "PROC:201\talice\t-\t1423\tpython3\tS\t-\t827365\tdatasets.run",
            "PROC:202\troot\t0\t0\tkworker\t\t-\t\t",
            "PROC:203\tbob\t0\t0\tsleep\tbad\tinf\t-1\t/private/script.py",
            "RESULT:ok",
            "<<<SM_END>>>"
        ]

        let snapshot = try ProcessProbe.parse(sample, collectedAt: .now).get()
        XCTAssertEqual(snapshot.processes.map(\.pid), [200, 201, 202, 203])
        let first = try XCTUnwrap(snapshot.processes.first)
        XCTAssertEqual(first.taskName, "训练 模型.py")
        XCTAssertEqual(first.stateCode, "R")
        XCTAssertEqual(first.elapsedSeconds, 3601)
        XCTAssertEqual(first.startTimeTicks, 827364)
        let second = snapshot.processes[1]
        XCTAssertEqual(second.taskName, "datasets.run")
        XCTAssertEqual(second.stateCode, "S")
        XCTAssertNil(second.elapsedSeconds)
        XCTAssertTrue(snapshot.processes.suffix(2).allSatisfy {
            $0.taskName == nil && $0.elapsedSeconds == nil && $0.stateCode == nil && $0.startTimeTicks == nil
        })
    }

    func testGPURecordsAreOptionalAndJoinedByPIDAndDevice() throws {
        var sample = [
            "<<<SM_PROCESS_BEGIN>>>",
            "MEMTOTAL:20480",
            "PROC:200\talice\t12.8\t1423\tpython",
            "PROC:300\tbob\t1.1\t1698\tbash",
            "RESULT:ok",
            "GPU:5, GPU-FIVE",
            "GPU:2, GPU-TWO",
            "VRAM:GPU-FIVE, 200, [N/A]",
            "VRAM:GPU-TWO, 200, 245",
            "VRAM:GPU-TWO, 200, 200",
            "VRAM:GPU-UNKNOWN, 200, 600",
            "VRAM:GPU-FIVE, 999, 21",
            "<<<SM_END>>>"
        ]
        var snapshot = try ProcessProbe.parse(sample, collectedAt: .now).get()
        XCTAssertFalse(snapshot.gpuDataAvailable)
        XCTAssertTrue(snapshot.processes.allSatisfy(\.gpus.isEmpty))

        sample.insert("GPUOK", at: 5)
        snapshot = try ProcessProbe.parse(sample, collectedAt: .now).get()
        XCTAssertTrue(snapshot.gpuDataAvailable)
        XCTAssertEqual(snapshot.processes[0].gpus.map(\.index), [2, 5])
        XCTAssertEqual(snapshot.processes[0].gpus[0].memoryBytes, 256_901_120)
        XCTAssertNil(snapshot.processes[0].gpus[1].memoryBytes)
        XCTAssertTrue(snapshot.processes[1].gpus.isEmpty)
    }

    func testRejectsMissingOrFailedProcessResponse() {
        for sample in [
            ["<<<SM_PROCESS_BEGIN>>>", "RESULT:error", "<<<SM_END>>>"],
            ["<<<SM_PROCESS_BEGIN>>>", "MEMTOTAL:8192", "RESULT:ok", "<<<SM_END>>>"],
            ["<<<SM_PROCESS_BEGIN>>>", "MEMTOTAL:8192", "PROC:10\troot\t12\t256\tbash", "RESULT:ok"]
        ] {
            XCTAssertThrowsError(try ProcessProbe.parse(sample, collectedAt: .now).get())
        }
    }
}
