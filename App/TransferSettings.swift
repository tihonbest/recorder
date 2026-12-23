import RecorderCore
import SwiftUI
import UniformTypeIdentifiers

struct TransferSettings: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var busy: Bool
    @State private var choosing = false
    @State private var restore = false
    @State private var message: String?
    var body: some View {
        Section("Перенос библиотеки") {
            Button("Сохранить копию в папку") { restore = false; choosing = true }
            Button("Добавить из копии") { restore = true; choosing = true }
            if busy { ProgressView("Перенос файлов") }
            if let message { Text(message).font(.footnote) }
            Text("Копия содержит аудио, документы, карточки и историю ИИ без шифрования. Выбери личную папку, например в iCloud Drive. Модели в копию не входят.").font(.footnote)
        }
        .disabled(busy)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                let loading = restore
                busy = true
                message = nil
                let root = store.repository.root
                Task {
                    defer { busy = false }
                    do {
                        message = try await Task.detached(priority: .userInitiated) {
                            let accessed = folder.startAccessingSecurityScopedResource()
                            defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
                            let repo = LibraryRepository(root: root)
                            if loading {
                                let count = try Transfer.restore(from: folder, to: repo)
                                return "Добавлено материалов — \(count)"
                            }
                            let url = try Transfer.export(from: repo, to: folder)
                            return "Сохранено в папке " + url.lastPathComponent
                        }.value
                        if loading { store.reload() }
                    } catch { message = error.localizedDescription }
                }
            } catch { message = error.localizedDescription }
        }
    }
}
