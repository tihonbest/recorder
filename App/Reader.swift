import PDFKit
import RecorderCore
import SwiftUI

struct BookReader: View {
    let item: RecorderCore.LibraryItem
    let url: URL
    @ObservedObject var store: WorkspaceStore
    @State private var pdf = PDFView()
    @State private var page = 0
    @State private var pages = 0
    @State private var searching = false
    @State private var query = ""
    @State private var result: PDFSelection?
    @State private var missing = false
    @State private var note: PageDraft?
    @State private var initialized = false
    @State private var failure = false
    @State private var pending: Task<Void, Never>?
    @Environment(\.scenePhase) private var phase
    private var state: ReadingState { store.item(item.id)?.reading ?? ReadingState() }

    var body: some View {
        VStack(spacing: 0) {
            if searching {
                HStack {
                    TextField("Поиск в PDF", text: $query)
                        .textFieldStyle(.roundedBorder).submitLabel(.search).onSubmit { search() }
                        .onChange(of: query) { _, _ in result = nil; missing = false }
                    Button("Далее") { search() }.disabled(query.isEmpty)
                    Button("Закрыть", systemImage: "xmark") {
                        searching = false
                        pdf.clearSelection()
                        result = nil
                        missing = false
                    }.labelStyle(.iconOnly)
                }.padding(10)
                if missing { Text("Совпадений в текстовом слое нет").font(.caption) }
            }
            if failure {
                ContentUnavailableView("Не удалось прочитать PDF", systemImage: "doc.badge.exclamationmark")
            } else {
                PDFHost(view: pdf)
                    .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: pdf)) { _ in
                        guard initialized, let current = pdf.currentPage, let doc = pdf.document else { return }
                        let next = doc.index(for: current)
                        guard next >= 0, next < pages, page != next else { return }
                        page = next
                        pending?.cancel()
                        pending = Task {
                            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                            persist()
                        }
                    }
                ProgressView(value: Double(page + 1), total: Double(max(1, pages)))
                HStack(spacing: 15) {
                    Button("Назад", systemImage: "chevron.left") { go(page - 1) }.disabled(page == 0)
                    Text("\(page + 1) / \(pages)").font(.caption.monospacedDigit())
                    Button("Вперёд", systemImage: "chevron.right") { go(page + 1) }.disabled(page + 1 >= pages)
                    Spacer()
                    Button("Поиск", systemImage: "magnifyingglass") { searching.toggle() }
                    Button("Закладка", systemImage: state.bookmarks.contains(page) ? "bookmark.fill" : "bookmark") {
                        change { $0.toggle(page) }
                    }
                    Menu {
                        Button("Заметка к странице", systemImage: "note.text") {
                            note = PageDraft(index: page, text: state.notes[page] ?? "")
                        }
                        Button("Добавить цитату", systemImage: "quote.opening") {
                            guard let text = pdf.currentSelection?.string, !text.isEmpty else { return }
                            change { $0.notes[page] = [$0.notes[page] ?? "", "«" + text + "»"].filter { !$0.isEmpty }.joined(separator: "\n") }
                        }.disabled(pdf.currentSelection?.string?.isEmpty != false)
                        Section("Закладки и заметки") {
                            ForEach(state.bookmarks.union(state.notes.keys).sorted(), id: \.self) { i in
                                Button("Страница \(i + 1)", systemImage: state.notes[i] == nil ? "bookmark" : "note.text") { go(i) }
                            }
                        }
                    } label: { Label("Страницы", systemImage: "list.bullet") }
                }.labelStyle(.iconOnly).padding(14)
            }
        }
        .onAppear {
            guard !initialized else { return }
            guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { failure = true; return }
            pages = doc.pageCount
            pdf.displayMode = .singlePageContinuous
            pdf.displayDirection = .vertical
            pdf.document = doc
            pdf.autoScales = true
            let saved = max(0, min(state.page, pages - 1))
            page = saved
            go(saved)
            initialized = true
        }
        .onDisappear { pending?.cancel(); persist() }
        .onChange(of: phase) { _, next in if next != .active { persist() } }
        .sheet(item: $note) { draft in
            PageNote(draft: draft) { text in
                try update { $0.notes[draft.index] = text.isEmpty ? nil : text }
            }
        }
    }

    private func go(_ index: Int) {
        guard index >= 0, index < pages, let target = pdf.document?.page(at: index) else { return }
        pdf.go(to: target)
    }
    private func search() {
        guard let doc = pdf.document, !query.isEmpty else { return }
        result = doc.findString(query, fromSelection: result, withOptions: .caseInsensitive)
            ?? doc.findString(query, fromSelection: nil, withOptions: .caseInsensitive)
        missing = result == nil
        if let result {
            pdf.setCurrentSelection(result, animate: false)
            pdf.go(to: result)
        }
    }
    private func persist() {
        guard initialized, store.item(item.id) != nil, state.page != page else { return }
        change { $0.page = page }
    }
    private func update(_ body: (inout ReadingState) -> Void) throws {
        try store.update(item.id) { book in
            var data = book.reading ?? ReadingState()
            body(&data)
            book.reading = data
        }
    }
    private func change(_ body: (inout ReadingState) -> Void) {
        do { try update(body) } catch { store.report(error) }
    }
}

private struct PDFHost: UIViewRepresentable {
    let view: PDFView
    func makeUIView(context: Context) -> PDFView { view }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}

private struct PageDraft: Identifiable {
    let index: Int
    let text: String
    var id: Int { index }
}

private struct PageNote: View {
    let draft: PageDraft
    let save: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var failure: String?
    var body: some View {
        NavigationStack {
            VStack {
                if let failure { Text(failure).foregroundStyle(.orange) }
                TextEditor(text: $text).padding()
            }
            .navigationTitle("Страница \(draft.index + 1)")
            .onAppear { text = draft.text }
            .interactiveDismissDisabled(text != draft.text)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        do { try save(text); dismiss() } catch { failure = error.localizedDescription }
                    }
                }
            }
        }
    }
}
