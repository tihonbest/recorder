import Foundation

/// Portable, additive snapshot. Only UUID-derived, regular files are imported.
public enum Transfer {
    public enum Failure: LocalizedError {
        case busy, invalid, conflict, unavailable
        public var errorDescription: String? {
            switch self {
            case .busy: return "Заверши запись или восстанови её из фрагментов перед переносом."
            case .invalid: return "В папке нет полной копии библиотеки Recorder."
            case .conflict: return "Найдены разные версии одного материала. Данные не заменены."
            case .unavailable: return "Файл материала недоступен. Проверь, что все файлы загружены на устройство."
            }
        }
    }

    private static func files(_ items: [LibraryItem], in repo: LibraryRepository) throws -> [URL] {
        var urls: [URL] = []
        for item in items {
            if item.kind == .recording, item.recordingStatus == .capturing { throw Failure.busy }
            if item.kind == .canvas {
                for page in [item.id] + (item.pageIDs ?? []) {
                    let url = repo.assetsURL.appendingPathComponent(page.uuidString + ".drawing")
                    if FileManager.default.fileExists(atPath: url.path) { urls.append(url) }
                }
            } else if item.kind.fileExtension != nil {
                let url = try repo.assetURL(for: item)
                guard repo.assetExists(for: item) else { throw Failure.unavailable }
                urls.append(url)
            }
        }
        return urls
    }

    private static func regular(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true && values.isSymbolicLink != true else { throw Failure.invalid }
    }

    public static func export(from repo: LibraryRepository, to parent: URL) throws -> URL {
        let fm = FileManager.default
        let catalog = try repo.load()
        let id = UUID().uuidString
        let target = parent.appendingPathComponent("Recorder-" + String(id.prefix(8)), isDirectory: true)
        let staging = parent.appendingPathComponent(".partial-" + id, isDirectory: true)
        let snapshot = LibraryRepository(root: staging)
        try snapshot.prepare()
        defer { try? fm.removeItem(at: staging) }
        for item in catalog.materials where item.kind == .recording {
            if try !repo.segments(item.id).isEmpty { throw Failure.busy }
        }
        for file in try files(catalog.materials, in: repo) {
            try regular(file)
            try fm.copyItem(at: file, to: snapshot.assetsURL.appendingPathComponent(file.lastPathComponent))
        }
        try snapshot.save(catalog)
        try fm.moveItem(at: staging, to: target)
        return target
    }

    public static func restore(from folder: URL, to repo: LibraryRepository) throws -> Int {
        let fm = FileManager.default
        let source = LibraryRepository(root: folder)
        try regular(source.catalogURL)
        let directory = try source.assetsURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directory.isDirectory == true && directory.isSymbolicLink != true else { throw Failure.invalid }
        let incoming = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: source.catalogURL)).validated()
        let current = try repo.load()
        let existing = Dictionary(uniqueKeysWithValues: current.materials.map { ($0.id, $0) })
        var additions: [LibraryItem] = []
        for item in incoming.materials {
            if let previous = existing[item.id] {
                guard previous == item else { throw Failure.conflict }
                let left = try files([previous], in: repo)
                let right = try files([item], in: source)
                guard left.count == right.count else { throw Failure.conflict }
                for (a,b) in zip(left, right) {
                    try regular(b)
                    guard a.lastPathComponent == b.lastPathComponent,
                          fm.contentsEqual(atPath: a.path, andPath: b.path) else { throw Failure.conflict }
                }
            } else { additions.append(item) }
        }
        let merged = try Catalog(materials: current.materials + additions).validated()
        var created: [URL] = []
        do {
            for file in try files(additions, in: source) {
                try regular(file)
                let target = repo.assetsURL.appendingPathComponent(file.lastPathComponent)
                guard !fm.fileExists(atPath: target.path) else { throw Failure.conflict }
                try fm.copyItem(at: file, to: target)
                created.append(target)
            }
            try repo.save(merged)
        } catch {
            for url in created { try? fm.removeItem(at: url) }
            throw error
        }
        return additions.count
    }
}
