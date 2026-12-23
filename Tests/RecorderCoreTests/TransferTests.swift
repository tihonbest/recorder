import XCTest
import Foundation
@testable import RecorderCore

final class TransferTests: XCTestCase {
    func testPortableSnapshotAndConflict() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let source = LibraryRepository(root: parent.appendingPathComponent("A"))
        let target = LibraryRepository(root: parent.appendingPathComponent("B"))
        var notebook = LibraryItem(kind: .canvas, title: "Notebook")
        let page = LibraryItem(kind: .canvas, title: "p2")
        notebook.pageIDs = [page.id]
        try source.writeDrawing(Data([7]), for: page)
        try source.save(Catalog(materials: [notebook]))
        let folder = try Transfer.export(from: source, to: parent)
        XCTAssertEqual(try Transfer.restore(from: folder, to: target), 1)
        XCTAssertEqual(try Transfer.restore(from: folder, to: target), 0)
        XCTAssertEqual(try Data(contentsOf: target.assetURL(for: page)), Data([7]))
        try target.writeDrawing(Data([8]), for: page)
        XCTAssertThrowsError(try Transfer.restore(from: folder, to: target))
        XCTAssertEqual(try Data(contentsOf: target.assetURL(for: page)), Data([8]))
    }
    func testIncompleteAudioCannotBeExported() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = LibraryRepository(root: root)
        try repo.save(Catalog(materials: [LibraryItem(kind: .recording, title: "Test")]))
        XCTAssertThrowsError(try Transfer.export(from: repo, to: root))
    }
}
