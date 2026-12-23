import AVFoundation
import Foundation
import PDFKit
import PencilKit
import RecorderCore
import SwiftUI

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var materials: [RecorderCore.LibraryItem] = []
    @Published private(set) var startupError: String?
    @Published var alert: String?
    let repository: LibraryRepository
    private var loaded = false

    init(repository: LibraryRepository? = nil) {
        let root = URL.applicationSupportDirectory.appendingPathComponent("Recorder", isDirectory: true)
        self.repository = repository ?? LibraryRepository(root: root)
        reload()
    }

    func reload() {
        do {
            var catalog = try repository.load()
            var recovered = false
            for i in catalog.materials.indices where catalog.materials[i].recordingStatus == .capturing {
                // A previously started session did not finish cleanly. Preserve its asset.
                let item = catalog.materials[i]
                let duration = (try? AVAudioPlayer(contentsOf: repository.assetURL(for: item)))?.duration ?? 0
                catalog.materials[i].recordingStatus = .interrupted
                catalog.materials[i].duration = duration.isFinite ? max(0, duration) : 0
                recovered = true
            }
            if recovered || !FileManager.default.fileExists(atPath: repository.catalogURL.path) {
                try repository.save(catalog)
            }
            materials = catalog.materials
            startupError = nil
            loaded = true
        } catch {
            loaded = false
            startupError = error.localizedDescription
        }
    }

    func item(_ id: UUID) -> RecorderCore.LibraryItem? { materials.first { $0.id == id } }

    func url(for item: RecorderCore.LibraryItem) -> URL? { try? repository.assetURL(for: item) }

    func hasAsset(_ item: RecorderCore.LibraryItem) -> Bool { repository.assetExists(for: item) }

    private func commit(_ next: [RecorderCore.LibraryItem]) throws {
        guard loaded else { throw StoreError.unavailable }
        // Publish only after the disk transaction succeeds.
        try repository.save(Catalog(materials: next))
        materials = next
    }

    func create(kind: MaterialKind, title: String, text: String = "") throws -> RecorderCore.LibraryItem {
        var item = RecorderCore.LibraryItem(kind: kind, title: title)
        item.text = text
        try commit([item] + materials)
        return item
    }

    func importRecording(_ source: URL) async throws -> RecorderCore.LibraryItem {
        guard loaded else { throw StoreError.unavailable }
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        var item = RecorderCore.LibraryItem(kind: .recording, title: source.deletingPathExtension().lastPathComponent)
        let url = try repository.assetURL(for: item)
        item.duration = try await Task.detached(priority: .userInitiated) {
            try AudioAssembler.merge([source], into: url)
        }.value
        item.recordingStatus = .ready
        do { try commit([item] + materials) }
        catch { try? repository.removeAsset(for: item); throw error }
        return item
    }

    func importPDF(_ source: URL) throws -> RecorderCore.LibraryItem {
        guard loaded else { throw StoreError.unavailable }
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: source), document.pageCount > 0, !document.isLocked else {
            throw StoreError.invalidPDF
        }
        let name = source.deletingPathExtension().lastPathComponent
        let item = RecorderCore.LibraryItem(kind: .book, title: name.isEmpty ? "Книга" : name)
        try repository.importAsset(from: source, for: item)
        do { try commit([item] + materials) }
        catch {
            try? repository.removeAsset(for: item)
            throw error
        }
        return item
    }

    func update(_ id: UUID, change: (inout RecorderCore.LibraryItem) -> Void) throws {
        var next = materials
        guard let index = next.firstIndex(where: { $0.id == id }) else { throw StoreError.missing }
        let previous = next[index]
        change(&next[index])
        guard next[index] != previous else { return }
        next[index].updatedAt = Date()
        try commit(next)
    }

    func finishRecording(_ id: UUID, duration: TimeInterval, interrupted: Bool) throws {
        try update(id) {
            $0.duration = duration.isFinite ? max(0, duration) : 0
            $0.recordingStatus = interrupted ? .interrupted : .ready
        }
    }

    func drawing(_ id: UUID) throws -> PKDrawing {
        let item = RecorderCore.LibraryItem(id: id, kind: .canvas, title: "")
        guard repository.assetExists(for: item) else { return PKDrawing() }
        return try PKDrawing(data: Data(contentsOf: repository.assetURL(for: item)))
    }

    func remove(_ id: UUID) throws {
        guard let item = item(id), item.recordingStatus != .capturing else { throw StoreError.unavailable }
        try commit(materials.filter { $0.id != id })
        // A failed metadata write must not destroy the only copy of the data.
        do { try repository.removeAsset(for: item) }
        catch { alert = "Материал скрыт из каталога, но удаление его файла не удалось: \(error.localizedDescription)" }
    }

    func report(_ error: Error) { alert = error.localizedDescription }
}

enum StoreError: LocalizedError {
    case unavailable, missing, invalidPDF
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Хранилище недоступно или материал ещё используется."
        case .missing: return "Материал больше не существует."
        case .invalidPDF: return "Не удалось открыть PDF. Возможно, файл повреждён или защищён паролем."
        }
    }
}
