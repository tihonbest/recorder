import RecorderCore
import SwiftUI
import UniformTypeIdentifiers

struct FavoriteButton: View {
    let item: RecorderCore.LibraryItem
    let store: WorkspaceStore
    var body: some View {
        Button(item.favorite == true ? "Из избранного" : "В избранное",
               systemImage: item.favorite == true ? "star.slash" : "star") {
            do { try store.update(item.id) { $0.favorite = $0.favorite != true } }
            catch { store.report(error) }
        }
    }
}

struct Waveform: View {
    let values: [Double]
    var body: some View {
        Canvas { context, size in
            let width = size.width / 64
            for i in 0..<64 {
                let index = i - 64 + values.count
                let power = index >= 0 ? CGFloat(values[index]) : 0
                let height = max(3, size.height * power)
                let rect = CGRect(x: width * CGFloat(i), y: (size.height - height) / 2,
                                  width: max(1, width * 0.6), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2),
                             with: .color(index >= 0 ? .red : .secondary.opacity(0.25)))
            }
        }.frame(height: 80).accessibilityHidden(true)
    }
}

struct OutputDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data, .pdf] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct TranscriptView: View {
    let item: RecorderCore.LibraryItem
    @ObservedObject var audio: AudioController
    @State private var document: OutputDocument?
    @State private var exporting = false
    @State private var filename = ""
    @State private var failure: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Menu("Сохранить текст", systemImage: "square.and.arrow.down") {
                Button("TXT") { export(item.text, "txt") }
                Button("Markdown") { export("# " + item.title + "\n\n" + item.text, "md") }
                if let cues = item.cues, !cues.isEmpty {
                    Button("Субтитры SRT") { export(Cue.subtitles(cues), "srt") }
                }
            }
            if let failure { Text(failure).foregroundStyle(.orange) }
            if let cues = item.cues, !cues.isEmpty {
                ForEach(cues.indices, id: \.self) { index in
                    let cue = cues[index]
                    VStack(alignment: .leading, spacing: 6) {
                        Button(formattedTime(cue.start), systemImage: "play.circle") {
                            if audio.playingID != item.id { audio.togglePlayback(item) }
                            if audio.playingID == item.id { audio.seek(cue.start) }
                        }
                        .disabled(audio.busy)
                        .font(.caption.monospacedDigit())
                        Text(cue.text).lineSpacing(4).textSelection(.enabled)
                    }
                }
            } else { Text(item.text).lineSpacing(4).textSelection(.enabled) }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .data,
                      defaultFilename: filename) { result in
            if case .failure(let error) = result { failure = error.localizedDescription }
        }
    }
    private func export(_ content: String, _ ext: String) {
        failure = nil
        document = OutputDocument(Data(content.utf8))
        filename = item.title.replacingOccurrences(of: "/", with: "-") + "." + ext
        exporting = true
    }
}

struct CardEditor: View {
    let source: RecorderCore.LibraryItem
    @ObservedObject var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var answer = ""
    @State private var failure: String?
    var body: some View {
        NavigationStack {
            Form {
                Section(source.title) {
                    TextField("Вопрос", text: $question, axis: .vertical)
                    TextField("Ответ", text: $answer, axis: .vertical).lineLimit(3...10)
                    if !source.text.isEmpty {
                        Button("Вставить текст материала") { answer = source.text }
                    }
                    if let failure { Text(failure).foregroundStyle(.orange) }
                }
                if let cards = store.item(source.id)?.cards, !cards.isEmpty {
                    Section("Карточки материала") {
                        ForEach(cards) { card in
                            DisclosureGroup(card.question) { Text(card.answer) }
                        }.onDelete { offsets in
                            do { try store.update(source.id) { $0.cards?.remove(atOffsets: offsets) } }
                            catch { failure = error.localizedDescription }
                        }
                    }
                }
            }
            .navigationTitle("Новая карточка")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Добавить") {
                        do {
                            let card = ReviewCard(question: question, answer: answer)
                            try store.update(source.id) { $0.cards = ($0.cards ?? []) + [card] }
                            dismiss()
                        } catch { failure = error.localizedDescription }
                    }.disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                               answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct ReviewSession: View {
    @ObservedObject var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var showing = false
    @State private var exam = false
    @State private var seen = Set<UUID>()
    @State private var correct = 0
    @State private var errorText: String?
    private var deck: [(RecorderCore.LibraryItem, ReviewCard)] {
        store.materials.flatMap { source in
            (source.cards ?? []).map { (source, $0) }
        }.filter { !seen.contains($0.1.id) && (exam || $0.1.due <= Date()) }
         .sorted { $0.1.due < $1.1.due }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Picker("Режим", selection: $exam) {
                    Text("По расписанию").tag(false)
                    Text("Экзамен").tag(true)
                }.pickerStyle(.segmented)
                .onChange(of: exam) { _, _ in seen = []; correct = 0; showing = false }
                if let (source, card) = deck.first {
                    Text(source.title).foregroundStyle(.secondary)
                    ScrollView {
                        Text(card.question).font(.system(.title, design: .serif)).frame(maxWidth: .infinity)
                        if showing { Divider().padding(); Text(card.answer).font(.title3).textSelection(.enabled) }
                    }
                    if let errorText { Text(errorText).foregroundStyle(.orange) }
                    if showing {
                        HStack {
                            Button("Повторить") { grade(card, source, false) }.buttonStyle(.bordered)
                            Button("Помню") { grade(card, source, true) }.buttonStyle(.borderedProminent)
                        }
                    } else { Button("Показать ответ") { showing = true }.buttonStyle(.borderedProminent) }
                } else {
                    ContentUnavailableView(seen.isEmpty ? "Нет карточек к повторению" : "Занятие завершено",
                        systemImage: "checkmark.circle", description: Text(seen.isEmpty
                            ? "Создай карточку через меню открытого материала или выбери экзамен."
                            : "Верных ответов — \(correct) из \(seen.count)."))
                }
            }.padding().frame(maxWidth: 660).navigationTitle("Повторение")
            .toolbar { Button("Готово") { dismiss() } }
        }
    }
    private func grade(_ card: ReviewCard, _ source: RecorderCore.LibraryItem, _ success: Bool) {
        do {
            if !exam {
                try store.update(source.id) { item in
                    if let i = item.cards?.firstIndex(where: { $0.id == card.id }) {
                        item.cards?[i].review(remembered: success)
                    }
                }
            }
            seen.insert(card.id)
            if success { correct += 1 }
            showing = false
        } catch { errorText = error.localizedDescription }
    }
}

struct TodayView: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var review: Bool
    let open: (RecorderCore.LibraryItem) -> Void
    private var due: Int { store.materials.flatMap { $0.cards ?? [] }.filter { $0.due <= Date() }.count }
    private var recent: [RecorderCore.LibraryItem] { Array(store.materials.sorted { $0.updatedAt > $1.updatedAt }.prefix(5)) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text("Мой день").font(.system(.largeTitle, design: .serif, weight: .bold))
                if due > 0 {
                    Button { review = true } label: {
                        Label("К повторению — \(due)", systemImage: "rectangle.stack")
                    }.buttonStyle(.borderedProminent)
                }
                if recent.isEmpty {
                    Text("Начни запись или создай конспект в библиотеке. Здесь появятся последние материалы.").foregroundStyle(.secondary)
                } else {
                    Text("Недавние").font(.headline)
                    ForEach(recent) { item in
                        Button { open(item) } label: { MaterialRow(item: item) }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }.padding(30).frame(maxWidth: 640, alignment: .leading)
        }
    }
}
