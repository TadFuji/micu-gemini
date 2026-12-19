// SPDX-License-Identifier: MIT

import XCTest
@testable import MicuCore

final class UsageStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("micu-usage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testRecordPersistReloadAndSummaryBuckets() throws {
        let fileURL = tempDir.appendingPathComponent("usage.json")
        let store = UsageStore(fileURL: fileURL)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!

        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 12, minute: 30))!
        let earlierToday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9, minute: 0))!
        let earlierThisMonth = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 18, minute: 0))!
        let lastMonth = calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 15, minute: 0))!

        try store.record(UsageRecord(
            timestamp: lastMonth,
            transcribeModel: "gemini-transcribe-1",
            transcribeUsage: TokenUsage(inputTokens: 1000, outputTokens: 100),
            polishModel: "gemini-3.5-flash-lite",
            polishUsage: TokenUsage(inputTokens: 500, outputTokens: 50)
        ))
        try store.record(UsageRecord(
            timestamp: earlierThisMonth,
            transcribeModel: "gemini-transcribe-1",
            transcribeUsage: TokenUsage(inputTokens: 200, outputTokens: 20),
            polishModel: "gemini-3.5-flash-lite",
            polishUsage: TokenUsage(inputTokens: 100, outputTokens: 10)
        ))
        try store.record(UsageRecord(
            timestamp: earlierToday,
            transcribeModel: "gemini-transcribe-1",
            transcribeUsage: TokenUsage(inputTokens: 150, outputTokens: 30),
            polishModel: nil,
            polishUsage: nil
        ))

        let reloadedStore = UsageStore(fileURL: fileURL)
        let summary = reloadedStore.summary(now: now, calendar: calendar)

        XCTAssertEqual(summary.today.requestCount, 1)
        XCTAssertEqual(summary.today.totalTokens, 180)
        XCTAssertEqual(summary.today.transcribeUsage.inputTokens, 150)

        XCTAssertEqual(summary.thisMonth.requestCount, 2)
        XCTAssertEqual(summary.thisMonth.totalTokens, 180 + 330)

        XCTAssertEqual(summary.allTime.requestCount, 3)
        XCTAssertEqual(summary.allTime.totalTokens, 180 + 330 + 1650)
        XCTAssertEqual(summary.allTime.transcribeUsage.inputTokens, 1350)
        XCTAssertEqual(summary.allTime.polishUsage.inputTokens, 600)

        // recentRecords は新しい順
        XCTAssertEqual(summary.recentRecords.count, 3)
        XCTAssertEqual(summary.recentRecords.first?.timestamp, earlierToday)
        XCTAssertEqual(summary.recentRecords.last?.timestamp, lastMonth)
    }

    func testEstimatedCostUSDForTranscribeAndFlashLite() {
        let record = UsageRecord(
            transcribeModel: "gemini-transcribe-1",
            transcribeUsage: TokenUsage(inputTokens: 1_000_000, outputTokens: 1_000_000),
            polishModel: "gemini-3.5-flash-lite",
            polishUsage: TokenUsage(inputTokens: 1_000_000, outputTokens: 900_000, thoughtTokens: 100_000)
        )
        // Transcribe: 1.25 + 7.50 = 8.75
        // Flash-Lite: 0.30 + 2.50 = 2.80
        // Total = 11.55
        XCTAssertEqual(record.estimatedCostUSD, 11.55, accuracy: 0.00001)
    }

    func testResetClearsAllRecords() throws {
        let fileURL = tempDir.appendingPathComponent("usage.json")
        let store = UsageStore(fileURL: fileURL)
        try store.record(UsageRecord(
            transcribeModel: "gemini-transcribe-1",
            transcribeUsage: TokenUsage(inputTokens: 100, outputTokens: 10)
        ))
        XCTAssertEqual(store.summary().allTime.requestCount, 1)

        try store.reset()
        let after = store.summary()
        XCTAssertEqual(after.allTime.requestCount, 0)
        XCTAssertEqual(after.allTime.totalTokens, 0)
        XCTAssertTrue(after.recentRecords.isEmpty)
    }

    func testCorruptedJSONCreatesBackupAndPreservesValidRecords() throws {
        let fileURL = tempDir.appendingPathComponent("usage.json")
        let partiallyCorruptedJSON = """
        [
          {
            "id": "11111111-1111-1111-1111-111111111111",
            "timestamp": "2026-12-10T10:00:00Z",
            "transcribeModel": "gemini-transcribe-1",
            "transcribeUsage": { "inputTokens": 120, "outputTokens": 30 }
          },
          {
            "id": "broken-element",
            "timestamp": "invalid-date"
          }
        ]
        """
        try Data(partiallyCorruptedJSON.utf8).write(to: fileURL)

        let store = UsageStore(fileURL: fileURL)
        try store.record(UsageRecord(
            transcribeModel: "gemini-transcribe-1",
            transcribeUsage: TokenUsage(inputTokens: 80, outputTokens: 20)
        ))

        let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertTrue(files.contains(where: { $0.hasPrefix("usage.corrupted-") && $0.hasSuffix(".json") }))

        let summary = store.summary()
        XCTAssertEqual(summary.allTime.requestCount, 2)
        XCTAssertEqual(summary.allTime.totalTokens, 150 + 100)
    }

    func testCompletelyInvalidJSONCreatesBackupWithoutCrashing() throws {
        let fileURL = tempDir.appendingPathComponent("usage.json")
        try Data("{not valid json".utf8).write(to: fileURL)

        let store = UsageStore(fileURL: fileURL)
        try store.record(UsageRecord(
            transcribeModel: "gemini-transcribe-1",
            transcribeUsage: TokenUsage(inputTokens: 50, outputTokens: 10)
        ))

        let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertTrue(files.contains(where: { $0.hasPrefix("usage.corrupted-") && $0.hasSuffix(".json") }))
        XCTAssertEqual(store.summary().allTime.requestCount, 1)
    }

    func testLegacyTokenUsageWithoutThoughtTokensDecodesSafely() throws {
        let json = """
        {"inputTokens": -10, "outputTokens": 25}
        """
        let decoded = try JSONDecoder().decode(TokenUsage.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.inputTokens, 0)
        XCTAssertEqual(decoded.outputTokens, 25)
        XCTAssertEqual(decoded.thoughtTokens, 0)
        XCTAssertEqual(decoded.totalTokens, 25)
    }

    func testConcurrentRecordAndSummaryAreThreadSafe() async throws {
        let fileURL = tempDir.appendingPathComponent("concurrent-usage.json")
        let store = UsageStore(fileURL: fileURL)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<25 {
                group.addTask {
                    try store.record(UsageRecord(
                        transcribeModel: "gemini-transcribe-1",
                        transcribeUsage: TokenUsage(inputTokens: 10 + i, outputTokens: 5)
                    ))
                    _ = store.summary()
                }
            }
            try await group.waitForAll()
        }

        XCTAssertEqual(store.summary().allTime.requestCount, 25)
    }

    func testRecordEnforces5000RecordRetentionCapKeepingNewest() throws {
        let fileURL = tempDir.appendingPathComponent("capped-usage.json")
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        var seedRecords: [UsageRecord] = []
        seedRecords.reserveCapacity(UsageStore.maxStoredRecords)
        for i in 0..<UsageStore.maxStoredRecords {
            seedRecords.append(UsageRecord(
                timestamp: baseDate.addingTimeInterval(Double(i)),
                transcribeModel: "gemini-transcribe-1",
                transcribeUsage: TokenUsage(inputTokens: 1, outputTokens: 1)
            ))
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(seedRecords)
        try data.write(to: fileURL)

        let store = UsageStore(fileURL: fileURL)
        let newestTimestamp = baseDate.addingTimeInterval(Double(UsageStore.maxStoredRecords + 10))
        try store.record(UsageRecord(
            timestamp: newestTimestamp,
            transcribeModel: "gemini-transcribe-1",
            transcribeUsage: TokenUsage(inputTokens: 42, outputTokens: 8)
        ))

        let loaded = store.loadRecords()
        XCTAssertEqual(loaded.count, UsageStore.maxStoredRecords)
        XCTAssertEqual(loaded.first?.timestamp, baseDate.addingTimeInterval(1))
        XCTAssertEqual(loaded.last?.timestamp, newestTimestamp)
        XCTAssertFalse(loaded.contains(where: { $0.timestamp == baseDate }))
    }

    func testUnknownModelEstimateModelCostUSDReturnsZero() {
        let usage = TokenUsage(inputTokens: 500_000, outputTokens: 250_000, thoughtTokens: 50_000)
        XCTAssertEqual(UsageRecord.estimateModelCostUSD(model: "unknown-model-v1", usage: usage), 0)
        XCTAssertEqual(UsageRecord.estimateModelCostUSD(model: "   ", usage: usage), 0)
    }

    func testNegativeTokenClampingInInitializer() {
        let clamped = TokenUsage(inputTokens: -15, outputTokens: -4, thoughtTokens: -9, totalTokens: -100)
        XCTAssertEqual(clamped.inputTokens, 0)
        XCTAssertEqual(clamped.outputTokens, 0)
        XCTAssertEqual(clamped.thoughtTokens, 0)
        XCTAssertEqual(clamped.totalTokens, 0)

        let partial = TokenUsage(inputTokens: -5, outputTokens: 20, thoughtTokens: -3, totalTokens: 0)
        XCTAssertEqual(partial.inputTokens, 0)
        XCTAssertEqual(partial.outputTokens, 20)
        XCTAssertEqual(partial.thoughtTokens, 0)
        XCTAssertEqual(partial.totalTokens, 20)
    }
}
