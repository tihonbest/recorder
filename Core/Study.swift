import Foundation

public struct ReviewCard: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var question: String
    public var answer: String
    public var due: Date
    public private(set) var streak: Int

    public init(question: String, answer: String, now: Date = Date()) {
        self.id = UUID()
        self.question = question
        self.answer = answer
        due = now
        streak = 0
    }

    public mutating func review(remembered: Bool, now: Date = Date()) {
        let intervals = [1, 3, 7, 14, 30, 60]
        if remembered {
            let index = min(max(streak, 0), intervals.count - 1)
            due = now.addingTimeInterval(Double(intervals[index]) * 86400)
            streak = index + 1
        } else {
            streak = 0
            due = now.addingTimeInterval(600)
        }
    }
}

public struct ReadingState: Codable, Equatable, Sendable {
    public var page: Int = 0
    public var bookmarks: Set<Int> = []
    public var notes: [Int: String] = [:]
    public init() {}
    public mutating func toggle(_ index: Int) {
        guard index >= 0 else { return }
        if !bookmarks.insert(index).inserted { bookmarks.remove(index) }
    }
}

public struct Cue: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
    private static func timestamp(_ seconds: Double) -> String {
        let value = Int((max(0, min(1e8, seconds.isFinite ? seconds : 0)) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", value / 3600000, value / 60000 % 60, value / 1000 % 60, value % 1000)
    }
    public static func subtitles(_ cues: [Self]) -> String {
        cues.filter { $0.end > $0.start && !$0.text.isEmpty }.enumerated().map { i, cue in
            "\(i + 1)\n\(timestamp(cue.start)) --> \(timestamp(cue.end))\n\(cue.text)\n"
        }.joined(separator: "\n")
    }
}

public struct AudioSlice: Equatable, Sendable {
    public let offset: Int64
    public let count: Int64
    public static func plan(frames: Int64, limit: Int64) -> [Self] {
        guard frames > 0, limit > 0 else { return [] }
        var slices = [Self]()
        var offset: Int64 = 0
        while offset < frames {
            let count = min(limit, frames - offset)
            slices.append(Self(offset: offset, count: count))
            offset += count
        }
        return slices
    }
}

public extension LibraryRepository {
    func partsDirectory(_ id: UUID) -> URL {
        assetsURL.appendingPathComponent(id.uuidString + ".parts", isDirectory: true)
    }
    func segments(_ id: UUID) throws -> [URL] {
        let folder = partsDirectory(id)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "caf" && Int($0.deletingPathExtension().lastPathComponent) != nil }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func removeSegments(_ id: UUID) throws {
        let folder = partsDirectory(id)
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }
}

public extension LibraryItem {
    func matches(_ term: String) -> Bool {
        if term.isEmpty || title.localizedCaseInsensitiveContains(term) || text.localizedCaseInsensitiveContains(term) {
            return true
        }
        if ocr?.values.contains(where: { $0.localizedCaseInsensitiveContains(term) }) == true { return true }
        return reading?.notes.values.contains(where: { $0.localizedCaseInsensitiveContains(term) }) == true
    }
}
