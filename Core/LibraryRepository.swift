import Foundation

public enum MaterialKind: String, Codable, CaseIterable, Sendable {
    case recording, note, canvas, book

    public var fileExtension: String? {
        switch self {
        case .recording: return "m4a"
        case .canvas: return "drawing"
        case .book: return "pdf"
        case .note: return nil
        }
    }
}

public enum RecordingStatus: String, Codable, Sendable {
    case none, capturing, ready, interrupted
}

public struct LibraryItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: MaterialKind
    public var title: String
    public var text: String
    public let createdAt: Date
    public var updatedAt: Date
    public var duration: TimeInterval
    public var recordingStatus: RecordingStatus
    // Optional fields keep the original catalog readable.
    public var favorite: Bool?
    public var conversation: [Exchange]?
    public var reading: ReadingState?
    public var cues: [Cue]?
    public var cards: [ReviewCard]?
    public var markers: [Double]?
    public var pageIDs: [UUID]?
    public var paper: String?
    public var ocr: [UUID: String]?

    public init(id: UUID = UUID(), kind: MaterialKind, title: String, now: Date = Date()) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = ""
        self.createdAt = now
        self.updatedAt = now
        self.duration = 0
        self.recordingStatus = kind == .recording ? .capturing : .none
    }
}

public struct Catalog: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public let schemaVersion: Int
    public var materials: [LibraryItem]

    public init(materials: [LibraryItem] = []) {
        self.schemaVersion = Self.currentVersion
        self.materials = materials
    }

    public func validated() throws -> Catalog {
        guard schemaVersion == Self.currentVersion else {
            throw RepositoryError.unsupportedSchema(schemaVersion)
        }
        guard Set(materials.map(\.id)).count == materials.count else {
            throw RepositoryError.duplicateID
        }
        guard materials.allSatisfy({ $0.duration.isFinite && $0.duration >= 0 }) else {
            throw RepositoryError.invalidDuration
        }
        guard materials.allSatisfy({
            $0.kind == .recording ? $0.recordingStatus != .none : $0.recordingStatus == .none
        }) else {
            throw RepositoryError.invalidStatus
        }
        let pages = materials.flatMap { $0.pageIDs ?? [] }
        let ids = Set(materials.map(\.id))
        guard Set(pages).count == pages.count, ids.isDisjoint(with: pages) else {
            throw RepositoryError.duplicateID
        }
        return self
    }
}

public enum RepositoryError: LocalizedError {
    case unsupportedSchema(Int), duplicateID, invalidDuration, invalidStatus, noAsset, assetExists, missingCatalogWithAssets

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let n): return "Неподдерживаемая версия каталога: \(n). Данные не изменены."
        case .duplicateID: return "В каталоге найдены повторяющиеся идентификаторы."
        case .invalidDuration: return "Некорректная длительность записи."
        case .invalidStatus: return "Некорректное состояние материала."
        case .noAsset: return "У этого материала нет отдельного файла."
        case .assetExists: return "Файл уже существует. Перезапись отменена."
        case .missingCatalogWithAssets: return "Каталог отсутствует, но сохранились файлы. Автоматический сброс отменён."
        }
    }
}

/// Synchronous storage boundary: one owner serializes all catalog changes.
/// Never replace a catalog which failed to decode with an empty catalog.
public struct LibraryRepository {
    public let root: URL
    private let fm: FileManager

    public init(root: URL, fileManager: FileManager = .default) {
        self.root = root
        self.fm = fileManager
    }

    public var catalogURL: URL { root.appendingPathComponent("catalog.json") }
    public var assetsURL: URL { root.appendingPathComponent("Assets", isDirectory: true) }

    public func prepare() throws {
        try fm.createDirectory(at: assetsURL, withIntermediateDirectories: true)
    }

    public func load() throws -> Catalog {
        try prepare()
        guard fm.fileExists(atPath: catalogURL.path) else {
            guard try fm.contentsOfDirectory(atPath: assetsURL.path).isEmpty else {
                throw RepositoryError.missingCatalogWithAssets
            }
            return Catalog()
        }
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL)).validated()
    }

    public func save(_ catalog: Catalog) throws {
        let valid = try catalog.validated()
        try prepare()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(valid).write(to: catalogURL, options: .atomic)
    }

    public func assetURL(for material: LibraryItem) throws -> URL {
        guard let ext = material.kind.fileExtension else { throw RepositoryError.noAsset }
        return assetsURL.appendingPathComponent(material.id.uuidString).appendingPathExtension(ext)
    }

    public func assetExists(for material: LibraryItem) -> Bool {
        guard let url = try? assetURL(for: material) else { return false }
        return fm.fileExists(atPath: url.path)
    }

    /// Import a fresh asset without replacing an existing file.
    public func importAsset(from source: URL, for material: LibraryItem) throws {
        try prepare()
        let target = try assetURL(for: material)
        guard !fm.fileExists(atPath: target.path) else { throw RepositoryError.assetExists }
        let temporary = assetsURL.appendingPathComponent(".import-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temporary) }
        try fm.copyItem(at: source, to: temporary)
        try fm.moveItem(at: temporary, to: target)
    }

    public func writeDrawing(_ data: Data, for material: LibraryItem) throws {
        guard material.kind == .canvas else { throw RepositoryError.noAsset }
        try prepare()
        try data.write(to: assetURL(for: material), options: .atomic)
    }

    public func removeAsset(for material: LibraryItem) throws {
        if material.kind == .recording { try removeSegments(material.id) }
        if material.kind == .canvas {
            for id in material.pageIDs ?? [] where id != material.id {
                let page = assetsURL.appendingPathComponent(id.uuidString + ".drawing")
                if fm.fileExists(atPath: page.path) { try fm.removeItem(at: page) }
            }
        }
        guard material.kind.fileExtension != nil else { return }
        let url = try assetURL(for: material)
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
    }
}
