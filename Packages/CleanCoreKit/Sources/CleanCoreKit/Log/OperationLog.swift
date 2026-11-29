import Foundation

/// One line in `~/Library/Logs/CleanAnalog/operations.jsonl`. Feeds the History screen.
public struct OperationRecord: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let date: Date
    public let module: ModuleID
    public let mode: RemoveMode
    public let dryRun: Bool
    public let succeededCount: Int
    public let failedCount: Int
    public let skippedCount: Int
    public let bytesEstimated: Int64
    public let bytesMeasured: Int64?
    public let paths: [String]
    public let failures: [RemoveFailure]

    public init(
        id: UUID = UUID(),
        date: Date,
        module: ModuleID,
        mode: RemoveMode,
        dryRun: Bool,
        succeededCount: Int,
        failedCount: Int,
        skippedCount: Int,
        bytesEstimated: Int64,
        bytesMeasured: Int64?,
        paths: [String],
        failures: [RemoveFailure]
    ) {
        self.id = id
        self.date = date
        self.module = module
        self.mode = mode
        self.dryRun = dryRun
        self.succeededCount = succeededCount
        self.failedCount = failedCount
        self.skippedCount = skippedCount
        self.bytesEstimated = bytesEstimated
        self.bytesMeasured = bytesMeasured
        self.paths = paths
        self.failures = failures
    }
}

public protocol OperationLogging: Sendable {
    func append(_ record: OperationRecord) throws
    func readAll() throws -> [OperationRecord]
}

/// Append-only JSON Lines log. Works on macOS and Linux.
public final class JSONLOperationLog: OperationLogging, @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent("Library/Logs/CleanAnalog/operations.jsonl")
    }

    public func append(_ record: OperationRecord) throws {
        lock.lock(); defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var line = try encoder.encode(record)
        line.append(0x0A)
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: fileURL.path) {
            try line.write(to: fileURL)
            return
        }
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    public func readAll() throws -> [OperationRecord] {
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        // Skip corrupted lines instead of failing the whole history.
        return text.split(separator: "\n").compactMap { line in
            try? decoder.decode(OperationRecord.self, from: Data(line.utf8))
        }
    }
}

public final class InMemoryOperationLog: OperationLogging, @unchecked Sendable {
    private var records: [OperationRecord]
    private let lock = NSLock()

    public init(records: [OperationRecord] = []) {
        self.records = records
    }

    public func append(_ record: OperationRecord) throws {
        lock.lock(); records.append(record); lock.unlock()
    }

    public func readAll() throws -> [OperationRecord] {
        lock.lock(); defer { lock.unlock() }
        return records
    }
}
