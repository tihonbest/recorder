import SwiftUI
import RecorderCore
import LocalText
import os

@MainActor
final class AssistantSession: ObservableObject {
    @Published var partial = ""
    @Published var running = false
    @Published var errorText: String?
    private var worker: Task<String, Error>?
    private var generation = UUID()

    func stop() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        running = false
        partial = ""
    }

    func send(_ question: String, source: String, item: RecorderCore.LibraryItem, store: WorkspaceStore) {
        guard !running else { return }
        let model = ModelFile.qwen
        guard model.bytes > 0 else { errorText = "Выбери файл Qwen GGUF в настройках."; return }
        guard UInt64(model.bytes) + 400_000_000 < UInt64(os_proc_available_memory()) else {
            errorText = "Мало свободной памяти. Выбери меньшую модель."
            return
        }
        let prompt = Exchange.prompt(history: item.conversation ?? [], source: source, question: question)
        let defaults = UserDefaults.standard
        let temperature = Float(defaults.object(forKey: "temperature") as? Double ?? 0.5)
        let budget = defaults.object(forKey: "maxTokens") as? Int ?? 384
        let gpu = defaults.bool(forKey: "gpu")
        let token = UUID()
        generation = token
        running = true
        partial = ""
        errorText = nil
        let job = Task.detached(priority: .userInitiated) { [weak self] in
            try LocalGenerator.generate(model: model.url, prompt: prompt, temperature: temperature, limit: budget, gpu: gpu) { [weak self] text in
                Task { @MainActor in
                    if let self, self.running && self.generation == token { self.partial = text }
                }
            }
        }
        worker = job
        Task {
            do {
                let answer = try await job.value
                guard generation == token else { return }
                let exchange = Exchange(request: question, response: answer)
                partial = answer
                try store.update(item.id) { $0.conversation = ($0.conversation ?? []) + [exchange] }
                partial = ""
            } catch {
                guard generation == token else { return }
                errorText = error.localizedDescription
            }
            running = false
            worker = nil
        }
    }
}

struct AssistantView: View {
    let source: RecorderCore.LibraryItem
    @ObservedObject var store: WorkspaceStore
    @StateObject private var session = AssistantSession()
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var include = true
    @State private var excerpt = ""
    @State private var editing = false
    private var item: RecorderCore.LibraryItem { store.item(source.id) ?? source }
    var body: some View {
        NavigationStack {
            VStack {
                List {
                    if (item.conversation ?? []).isEmpty && !session.running {
                        Text("Задай вопрос по материалу или выбери действие. Ответы сохраняются в этом материале.").foregroundStyle(.secondary)
                    }
                    ForEach(item.conversation ?? []) { pair in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(pair.request).font(.headline)
                            markdown(pair.response)
                            ShareLink(item: pair.response) { Label("Поделиться", systemImage: "square.and.arrow.up") }
                                .font(.caption)
                        }.swipeActions {
                            Button("Удалить", role: .destructive) {
                                do { try store.update(item.id) { $0.conversation?.removeAll { $0.id == pair.id } } }
                                catch { session.errorText = error.localizedDescription }
                            }.disabled(session.running)
                        }
                    }
                    if session.running { ProgressView("Qwen") }
                    if !session.partial.isEmpty { markdown(session.partial) }
                    if let message = session.errorText { Text(message).foregroundStyle(.orange) }
                }.listStyle(.plain)
                VStack(spacing: 10) {
                    HStack {
                        if !excerpt.isEmpty {
                            Toggle("Материал", isOn: $include).fixedSize()
                        }
                        Button("Фрагмент") { editing = true }
                        Spacer()
                        Menu("Действия") {
                            ForEach(["Составь конспект", "Кратко перескажи", "Выпиши задачи", "Объясни простыми словами", "Предложи название", "Исправь ошибки"], id: \.self) { text in
                                Button(text) { question = text }
                            }
                        }
                    }.font(.subheadline)
                    HStack {
                        TextField("Вопрос", text: $question, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...5)
                        if session.running {
                            Button("Стоп", systemImage: "stop.circle.fill") { session.stop() }.labelStyle(.iconOnly)
                        } else {
                            Button("Отправить", systemImage: "arrow.up.circle.fill") {
                                session.send(question, source: include ? excerpt : "", item: item, store: store)
                            }.labelStyle(.iconOnly).font(.title2).disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }.padding()
            }
            .navigationTitle("Локальный ИИ").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Закрыть") { dismiss() } }
            .onAppear {
                if excerpt.isEmpty {
                    let text = item.text
                    let notes = (item.reading?.notes ?? [:]).sorted { $0.key < $1.key }.map(\.value)
                    let ink = ([item.id] + (item.pageIDs ?? [])).compactMap { item.ocr?[$0] }
                    excerpt = ([text] + notes + ink).filter { !$0.isEmpty }.joined(separator: "\n")
                }
            }
            .onDisappear { session.stop() }
            .sheet(isPresented: $editing) {
                NavigationStack {
                    TextEditor(text: $excerpt).padding().navigationTitle("Фрагмент для ИИ")
                        .toolbar { Button("Готово") { include = true; editing = false } }
                }
            }
        }
    }

    private func markdown(_ text: String) -> some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)).textSelection(.enabled)
    }
}
