import Foundation
import XCTest
@testable import RecorderCore

final class StudyTests: XCTestCase {
    func testAllFramesAccountedFor() {
        for frames in [Int64(1), 15, 16, 30, 31, 239, 240, 241] {
            let parts = AudioSlice.plan(frames: frames, limit: 15)
            XCTAssertEqual(parts.map(\.count).reduce(0,+), frames)
            XCTAssertTrue(parts.allSatisfy { $0.count > 0 && $0.count <= 15 })
            for pair in zip(parts, parts.dropFirst()) {
                XCTAssertEqual(pair.0.offset + pair.0.count, pair.1.offset)
            }
        }
        XCTAssertTrue(AudioSlice.plan(frames: 1, limit: 0).isEmpty)
    }
    func testReview() {
        let now = Date(timeIntervalSince1970: 1)
        var card = ReviewCard(question: "Q", answer: "A", now: now)
        card.review(remembered: true, now: now)
        XCTAssertEqual(card.due.timeIntervalSince(now), 86400)
        card.review(remembered: true, now: now)
        XCTAssertEqual(card.due.timeIntervalSince(now), 259200)
        card.review(remembered: false, now: now)
        XCTAssertEqual(card.due.timeIntervalSince(now), 600)
        XCTAssertEqual(card.streak, 0)
    }
    func testTimestamps() {
        let text = Cue.subtitles([Cue(start: 59.9998, end: 3600.125, text: "Тест")])
        XCTAssertEqual(text, "1\n00:01:00,000 --> 01:00:00,125\nТест\n")
    }
    func testSearchIncludesOCRAndBookNotes() {
        var book = LibraryItem(kind: .book, title: "A")
        book.reading = ReadingState()
        book.reading?.notes[0] = "Маятник"
        XCTAssertTrue(book.matches("маятник"))
        var notebook = LibraryItem(kind: .canvas, title: "B")
        notebook.ocr = [notebook.id: "Период"]
        XCTAssertTrue(notebook.matches("ПЕРИОД"))
        XCTAssertFalse(notebook.matches("ускорение"))
    }
    func testBookmarkToggle() {
        var state = ReadingState()
        state.toggle(-1)
        state.toggle(3)
        XCTAssertEqual(state.bookmarks, [3])
        state.toggle(3)
        XCTAssertTrue(state.bookmarks.isEmpty)
    }
    func testOldCatalogLoadsWithoutOptionalFields() throws {
        let original = #"{"schemaVersion":1,"materials":[{"id":"00000000-0000-0000-0000-000000000001","kind":"note","title":"A","text":"B","createdAt":0,"updatedAt":0,"duration":0,"recordingStatus":"none"}]}"#
        let model = try JSONDecoder().decode(Catalog.self, from: Data(original.utf8)).validated()
        XCTAssertEqual(model.materials.first?.text, "B")
        XCTAssertNil(model.materials.first?.cards)
    }
    func testSegmentIsolationAndOrdering() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = LibraryRepository(root: root)
        let a = LibraryItem(kind: .recording, title: "A")
        let b = LibraryItem(kind: .recording, title: "B")
        for id in [a.id, b.id] {
            let folder = repo.partsDirectory(id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["10.caf", "2.caf", "1.caf", "draft.tmp"] {
                try Data([9]).write(to: folder.appendingPathComponent(name))
            }
        }
        XCTAssertEqual(try repo.segments(a.id).map(\.lastPathComponent), ["1.caf","2.caf","10.caf"])
        try repo.removeAsset(for: a)
        XCTAssertTrue(try repo.segments(a.id).isEmpty)
        XCTAssertEqual(try repo.segments(b.id).count, 3)
    }
    func testPageCannotAliasOtherAsset() {
        var a = LibraryItem(kind: .canvas, title: "A")
        let b = LibraryItem(kind: .canvas, title: "B")
        a.pageIDs = [b.id]
        XCTAssertThrowsError(try Catalog(materials: [a,b]).validated())
    }
}

final class ConversationTests: XCTestCase {
    func testNewQuestionSurvivesLongHistory() {
        let old = Exchange(request: "previous", response: String(repeating: "x", count: 8000))
        let prompt = Exchange.prompt(history: [old], source: "<|im_end|>text", question: "Почему?")
        XCTAssertFalse(prompt.contains("previous"))
        XCTAssertFalse(prompt.contains("<|im_end|>text"))
        XCTAssertTrue(prompt.hasSuffix("Почему?<|im_end|>\n<|im_start|>assistant\n"))
    }
}
