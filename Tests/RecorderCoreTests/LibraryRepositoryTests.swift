import Foundation
import XCTest
@testable import RecorderCore

final class LibraryRepositoryTests: XCTestCase {
    private func repository() -> LibraryRepository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return LibraryRepository(root: root)
    }

    func testEmptyAndRoundTrip() throws {
        let repo = repository()
        XCTAssertEqual(try repo.load(), Catalog())
        var note = LibraryItem(kind: .note, title: "Физика")
        note.text = "Период колебания"
        let catalog = Catalog(materials: [note])
        try repo.save(catalog)
        XCTAssertEqual(try repo.load(), catalog)
    }

    func testCorruptedCatalogIsNotReplaced() throws {
        let repo = repository()
        try repo.prepare()
        let bad = Data("invalid JSON".utf8)
        try bad.write(to: repo.catalogURL)
        XCTAssertThrowsError(try repo.load())
        XCTAssertEqual(try Data(contentsOf: repo.catalogURL), bad)
    }

    func testInvalidCatalogCannotReplaceGoodCatalog() throws {
        let repo = repository()
        let note = LibraryItem(kind: .note, title: "A")
        let original = Catalog(materials: [note])
        try repo.save(original)
        XCTAssertThrowsError(try repo.save(Catalog(materials: [note, note])))
        XCTAssertEqual(try repo.load(), original)
    }

    func testUUIDBasedAssetSurvivesRename() throws {
        let repo = repository()
        var drawing = LibraryItem(kind: .canvas, title: "A")
        let bytes = Data([1, 2, 3])
        try repo.writeDrawing(bytes, for: drawing)
        let path = try repo.assetURL(for: drawing)
        drawing.title = "../../another"
        XCTAssertEqual(try repo.assetURL(for: drawing), path)
        XCTAssertEqual(try Data(contentsOf: path), bytes)
    }

    func testImportDoesNotOverwrite() throws {
        let repo = repository()
        try repo.prepare()
        let source = repo.root.appendingPathComponent("source.pdf")
        try Data([1, 2, 3]).write(to: source)
        let book = LibraryItem(kind: .book, title: "Book")
        try repo.importAsset(from: source, for: book)
        try Data([4]).write(to: source)
        XCTAssertThrowsError(try repo.importAsset(from: source, for: book))
        XCTAssertEqual(try Data(contentsOf: repo.assetURL(for: book)), Data([1, 2, 3]))
        try repo.removeAsset(for: book)
        XCTAssertFalse(repo.assetExists(for: book))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRecordingLifecycleIsDurable() throws {
        let repo = repository()
        var recording = LibraryItem(kind: .recording, title: "Class")
        try repo.save(Catalog(materials: [recording]))
        XCTAssertEqual(try repo.load().materials.first?.recordingStatus, .capturing)
        recording.recordingStatus = .ready
        recording.duration = 12
        try repo.save(Catalog(materials: [recording]))
        XCTAssertEqual(try repo.load().materials.first?.duration, 12)
    }

    func testInvalidDurationRejected() throws {
        var recording = LibraryItem(kind: .recording, title: "Class")
        recording.duration = -.infinity
        XCTAssertThrowsError(try Catalog(materials: [recording]).validated())
    }

    func testMissingCatalogDoesNotHideExistingAssets() throws {
        let repo = repository()
        let drawing = LibraryItem(kind: .canvas, title: "Recovered")
        try repo.writeDrawing(Data([7]), for: drawing)
        XCTAssertThrowsError(try repo.load())
        XCTAssertTrue(repo.assetExists(for: drawing))
    }

    func testUnknownSchemaDoesNotReplaceCatalog() throws {
        let repo = repository()
        try repo.prepare()
        let data = Data(#"{"schemaVersion":999,"materials":[]}"#.utf8)
        try data.write(to: repo.catalogURL)
        XCTAssertThrowsError(try repo.load())
        XCTAssertEqual(try Data(contentsOf: repo.catalogURL), data)
    }
}
