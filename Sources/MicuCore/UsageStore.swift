// SPDX-License-Identifier: MIT

import Foundation

/// Token count breakdown returned by Gemini API calls.
///
/// Negative token counts are clamped to `0` on initialization and decoding.
/// Conforms to `Sendable` as an immutable value type.
public struct TokenUsage: Codable, Sendable, Equatable {
    /// Number of prompt/input tokens billed.
    public let inputTokens: Int
    /// Number of visible output tokens generated.
    public let outputTokens: Int
    /// Number of internal reasoning (`thought`) tokens billed.
    public let thoughtTokens: Int
    /// Total token count reported by the API, or the sum of clamped components when omitted/non-positive.
    public let totalTokens: Int

    /// Zero-valued token usage constant.
    public static let zero = TokenUsage(inputTokens: 0, outputTokens: 0, thoughtTokens: 0, totalTokens: 0)

    /// Creates a token usage summary, clamping negative counts to zero.
    ///
    /// - Parameters:
    ///   - inputTokens: Input token count (clamped to `>= 0`).
    ///   - outputTokens: Output token count (clamped to `>= 0`).
    ///   - thoughtTokens: Number of reasoning tokens. Negative counts become zero. Defaults to `0`.
    ///   - totalTokens: Optional explicit total token count. When `nil` or `<= 0`, uses the sum of the clamped counts.
    public init(inputTokens: Int, outputTokens: Int, thoughtTokens: Int = 0, totalTokens: Int? = nil) {
        let safeInput = max(0, inputTokens)
        let safeOutput = max(0, outputTokens)
        let safeThought = max(0, thoughtTokens)
        let computed = safeInput + safeOutput + safeThought
        self.inputTokens = safeInput
        self.outputTokens = safeOutput
        self.thoughtTokens = safeThought
        if let totalTokens, totalTokens > 0 {
            self.totalTokens = totalTokens
        } else {
            self.totalTokens = computed
        }
    }

    /// Decodes a token usage payload, defaulting missing fields to zero and clamping negatives.
    ///
    /// - Parameter decoder: Decoder to read keyed token fields from.
    /// - Throws: `DecodingError` if present token fields have incompatible types.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawInput = try container.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        let rawOutput = try container.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        let rawThought = try container.decodeIfPresent(Int.self, forKey: .thoughtTokens) ?? 0
        let rawTotal = try container.decodeIfPresent(Int.self, forKey: .totalTokens)
        self.init(
            inputTokens: rawInput,
            outputTokens: rawOutput,
            thoughtTokens: rawThought,
            totalTokens: rawTotal
        )
    }

    /// Sums two ``TokenUsage`` values component-wise.
    ///
    /// - Parameters:
    ///   - lhs: Left-hand token usage.
    ///   - rhs: Right-hand token usage.
    /// - Returns: Combined ``TokenUsage`` with summed counts.
    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            thoughtTokens: lhs.thoughtTokens + rhs.thoughtTokens,
            totalTokens: lhs.totalTokens + rhs.totalTokens
        )
    }
}

/// Recorded token usage and cost metadata for a single dictation request.
///
/// Conforms to `Sendable` as an immutable value type.
public struct UsageRecord: Identifiable, Codable, Sendable, Equatable {
    /// Unique identifier for this usage record.
    public let id: UUID
    /// Timestamp when the dictation request completed.
    public let timestamp: Date
    /// Gemini model identifier used for audio transcription.
    public let transcribeModel: String
    /// Token usage consumed by the transcription request.
    public let transcribeUsage: TokenUsage
    /// Optional Gemini model identifier used for polishing or English translation.
    public let polishModel: String?
    /// Optional token usage consumed by the polish or translation request.
    public let polishUsage: TokenUsage?

    /// Creates a usage record.
    ///
    /// - Parameters:
    ///   - id: Unique record identifier. Defaults to a new `UUID`.
    ///   - timestamp: Request timestamp. Defaults to the current date.
    ///   - transcribeModel: Transcription model identifier.
    ///   - transcribeUsage: Token usage for transcription.
    ///   - polishModel: Optional polish model identifier. Defaults to `nil`.
    ///   - polishUsage: Optional token usage for polishing. Defaults to `nil`.
    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        transcribeModel: String,
        transcribeUsage: TokenUsage,
        polishModel: String? = nil,
        polishUsage: TokenUsage? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.transcribeModel = transcribeModel
        self.transcribeUsage = transcribeUsage
        self.polishModel = polishModel
        self.polishUsage = polishUsage
    }

    /// Combined input tokens across transcription and optional polishing.
    public var totalInputTokens: Int {
        transcribeUsage.inputTokens + (polishUsage?.inputTokens ?? 0)
    }

    /// Combined output and thought tokens across transcription and optional polishing.
    public var totalOutputTokens: Int {
        transcribeUsage.outputTokens + transcribeUsage.thoughtTokens
            + (polishUsage?.outputTokens ?? 0) + (polishUsage?.thoughtTokens ?? 0)
    }

    /// Combined total tokens across transcription and optional polishing.
    public var totalTokens: Int {
        transcribeUsage.totalTokens + (polishUsage?.totalTokens ?? 0)
    }

    /// Estimated API cost in USD across transcription and optional polishing.
    public var estimatedCostUSD: Double {
        var cost = Self.estimateModelCostUSD(model: transcribeModel, usage: transcribeUsage)
        if let polishModel, let polishUsage {
            cost += Self.estimateModelCostUSD(model: polishModel, usage: polishUsage)
        }
        return cost
    }

    /// Estimates API cost in USD for a known Gemini model and token usage.
    ///
    /// Unknown model identifiers return `0`.
    ///
    /// - Parameters:
    ///   - model: Gemini model identifier (case-insensitive).
    ///   - usage: Token counts consumed by the call.
    /// - Returns: Estimated cost in US dollars, or `0` if pricing for `model` is unknown.
    public static func estimateModelCostUSD(model: String, usage: TokenUsage) -> Double {
        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inputRatePerMillion: Double
        let outputRatePerMillion: Double

        if normalized == "gemini-transcribe-1" {
            inputRatePerMillion = 1.25
            outputRatePerMillion = 7.50
        } else if normalized == "gemini-3.5-flash-lite" {
            inputRatePerMillion = 0.30
            outputRatePerMillion = 2.50
        } else {
            return 0
        }

        let inputCost = Double(usage.inputTokens) * inputRatePerMillion / 1_000_000.0
        let outputCost = Double(usage.outputTokens + usage.thoughtTokens) * outputRatePerMillion / 1_000_000.0
        return inputCost + outputCost
    }
}

/// Aggregated usage totals for a time bucket (today, this month, or all time).
///
/// Conforms to `Sendable` as an immutable value type.
public struct UsageBucketSummary: Sendable, Equatable {
    /// Number of dictation requests in this bucket.
    public let requestCount: Int
    /// Summed transcription token usage.
    public let transcribeUsage: TokenUsage
    /// Summed polishing/translation token usage.
    public let polishUsage: TokenUsage
    /// Total tokens across all requests in this bucket.
    public let totalTokens: Int
    /// Total estimated USD cost across all requests in this bucket.
    public let estimatedCostUSD: Double

    /// Empty bucket summary with zero counts and costs.
    public static let empty = UsageBucketSummary(
        requestCount: 0,
        transcribeUsage: .zero,
        polishUsage: .zero,
        totalTokens: 0,
        estimatedCostUSD: 0
    )

    /// Creates a usage bucket summary.
    ///
    /// - Parameters:
    ///   - requestCount: Number of requests.
    ///   - transcribeUsage: Aggregated transcription tokens.
    ///   - polishUsage: Aggregated polishing tokens.
    ///   - totalTokens: Total token count.
    ///   - estimatedCostUSD: Total estimated USD cost.
    public init(
        requestCount: Int,
        transcribeUsage: TokenUsage,
        polishUsage: TokenUsage,
        totalTokens: Int,
        estimatedCostUSD: Double
    ) {
        self.requestCount = requestCount
        self.transcribeUsage = transcribeUsage
        self.polishUsage = polishUsage
        self.totalTokens = totalTokens
        self.estimatedCostUSD = estimatedCostUSD
    }
}

/// Combined dashboard metrics across today, this month, all time, and recent requests.
///
/// Conforms to `Sendable` as an immutable value type.
public struct UsageDashboardSummary: Sendable, Equatable {
    /// Aggregated usage for the current calendar day.
    public let today: UsageBucketSummary
    /// Aggregated usage for the current calendar month.
    public let thisMonth: UsageBucketSummary
    /// Aggregated usage across all retained records.
    public let allTime: UsageBucketSummary
    /// Up to 10 most recent usage records sorted newest-first.
    public let recentRecords: [UsageRecord]

    /// Empty dashboard summary with no records.
    public static let empty = UsageDashboardSummary(
        today: .empty,
        thisMonth: .empty,
        allTime: .empty,
        recentRecords: []
    )

    /// Creates a usage dashboard summary.
    ///
    /// - Parameters:
    ///   - today: Today's bucket summary.
    ///   - thisMonth: Current month's bucket summary.
    ///   - allTime: All-time bucket summary.
    ///   - recentRecords: Recent usage records (newest-first).
    public init(
        today: UsageBucketSummary,
        thisMonth: UsageBucketSummary,
        allTime: UsageBucketSummary,
        recentRecords: [UsageRecord]
    ) {
        self.today = today
        self.thisMonth = thisMonth
        self.allTime = allTime
        self.recentRecords = recentRecords
    }
}

/// Thread-safe JSON persistence store for API token usage history (`usage.json`).
///
/// Marked `@unchecked Sendable`; all disk reads, atomic writes, and corrupted-file backups are
/// serialized internally via an `NSLock`.
public final class UsageStore: @unchecked Sendable {
    /// Maximum number of usage records retained on disk (`5000`).
    public static let maxStoredRecords = 5000

    /// Default usage file location under the user's Application Support `micu-gemini` directory.
    public static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("micu-gemini", isDirectory: true)
            .appendingPathComponent("usage.json", isDirectory: false)
    }

    /// Filesystem URL of the JSON file managed by this store.
    public let fileURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var lastBackedUpCorruptedData: Data?

    /// Creates a usage store bound to a JSON file URL.
    ///
    /// - Parameters:
    ///   - fileURL: Destination JSON file URL. Defaults to ``defaultFileURL``.
    ///   - fileManager: File manager used for directory creation and file queries. Defaults to `.default`.
    public init(fileURL: URL = UsageStore.defaultFileURL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    /// Loads all stored usage records, returning an empty array if the file is missing or unreadable.
    ///
    /// If the JSON file is partially corrupted, valid elements are salvaged and a backup file is written.
    ///
    /// - Returns: Array of decoded ``UsageRecord`` entries.
    public func loadRecords() -> [UsageRecord] {
        lock.withLock {
            (try? readRecordsLocked()) ?? []
        }
    }

    /// Appends a usage record and trims older records to ``maxStoredRecords``.
    ///
    /// - Parameter item: Usage record to persist.
    /// - Throws: File system or JSON encoding errors if persistence fails.
    public func record(_ item: UsageRecord) throws {
        try lock.withLock {
            var records = try readRecordsLocked()
            records.append(item)
            if records.count > Self.maxStoredRecords {
                records.sort(by: { $0.timestamp < $1.timestamp })
                records = Array(records.suffix(Self.maxStoredRecords))
            }
            try saveRecordsLocked(records)
        }
    }

    /// Clears all stored usage records by writing an empty JSON array.
    ///
    /// - Throws: File system or JSON encoding errors if writing fails.
    public func reset() throws {
        try lock.withLock {
            try saveRecordsLocked([])
        }
    }

    /// Computes aggregated usage summaries for today, the current month, and all time.
    ///
    /// - Parameters:
    ///   - now: Reference timestamp defining "today" and "this month". Defaults to the current date.
    ///   - calendar: Calendar used to compute day and month boundaries. Defaults to `.current`.
    /// - Returns: Computed ``UsageDashboardSummary``.
    public func summary(now: Date = Date(), calendar: Calendar = .current) -> UsageDashboardSummary {
        let records = loadRecords()
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? Date.distantFuture
        let monthComponents = calendar.dateComponents([.year, .month], from: now)
        let startOfMonth = calendar.date(from: monthComponents) ?? startOfToday
        let startOfNextMonth = calendar.date(byAdding: .month, value: 1, to: startOfMonth) ?? Date.distantFuture

        let todayRecords = records.filter { $0.timestamp >= startOfToday && $0.timestamp < startOfTomorrow }
        let monthRecords = records.filter { $0.timestamp >= startOfMonth && $0.timestamp < startOfNextMonth }
        let recent = Array(records.sorted(by: { $0.timestamp > $1.timestamp }).prefix(10))

        return UsageDashboardSummary(
            today: Self.aggregate(todayRecords),
            thisMonth: Self.aggregate(monthRecords),
            allTime: Self.aggregate(records),
            recentRecords: recent
        )
    }

    private func readRecordsLocked() throws -> [UsageRecord] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        if data.isEmpty {
            return []
        }

        do {
            return try decoder.decode([UsageRecord].self, from: data)
        } catch {
            backupCorruptedFileLocked(data: data)
            return salvageValidRecordsLocked(from: data)
        }
    }

    private func backupCorruptedFileLocked(data: Data) {
        if lastBackedUpCorruptedData == data {
            return
        }
        lastBackedUpCorruptedData = data
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let shortId = String(UUID().uuidString.prefix(8))
        let backupURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent("usage.corrupted-\(stamp)-\(shortId).json", isDirectory: false)
        try? data.write(to: backupURL, options: .atomic)
    }

    private func salvageValidRecordsLocked(from data: Data) -> [UsageRecord] {
        guard let rawArray = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return []
        }
        var salvaged: [UsageRecord] = []
        for element in rawArray {
            guard JSONSerialization.isValidJSONObject(element),
                  let elementData = try? JSONSerialization.data(withJSONObject: element),
                  let record = try? decoder.decode(UsageRecord.self, from: elementData) else {
                continue
            }
            salvaged.append(record)
        }
        return salvaged
    }

    private func saveRecordsLocked(_ records: [UsageRecord]) throws {
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let data = try encoder.encode(records)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func aggregate(_ records: [UsageRecord]) -> UsageBucketSummary {
        var transcribeSum = TokenUsage.zero
        var polishSum = TokenUsage.zero
        var totalTokens = 0
        var cost = 0.0

        for record in records {
            transcribeSum = transcribeSum + record.transcribeUsage
            if let polishUsage = record.polishUsage {
                polishSum = polishSum + polishUsage
            }
            totalTokens += record.totalTokens
            cost += record.estimatedCostUSD
        }

        return UsageBucketSummary(
            requestCount: records.count,
            transcribeUsage: transcribeSum,
            polishUsage: polishSum,
            totalTokens: totalTokens,
            estimatedCostUSD: cost
        )
    }
}
