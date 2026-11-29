import Foundation

protocol MeasurementHistoryStoring {
    func load() -> [HistoryRecord]
    func save(_ records: [HistoryRecord])
    func clear()
}

/// Atomically stores the most recent 30 speed test / protocol comparison records as JSON in Application Support.
/// Contains zero credentials, tokens, UUIDs, passwords, or raw HTML response bodies.
struct FileMeasurementHistoryStore: MeasurementHistoryStoring {
    static let maxRecords = 30

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("Quduoduo", isDirectory: true)
            self.fileURL = dir.appendingPathComponent("measurement-history.json", isDirectory: false)
        }
    }

    func load() -> [HistoryRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([HistoryRecord].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(Self.maxRecords))
    }

    func save(_ records: [HistoryRecord]) {
        let trimmed = Array(records.prefix(Self.maxRecords))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(trimmed) else { return }

        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic])
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
