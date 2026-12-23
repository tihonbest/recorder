import RecorderCore
import SwiftUI
import UniformTypeIdentifiers

private enum Section: String, CaseIterable, Identifiable {
    case recordings, notes, books
    var id: Self { self }
    var title: String {
        switch self {
        case .recordings: return "Записи"
        case .notes: return "Конспекты"
        case .books: return "Книги"
        }
    }
    var symbol: String {
        switch self {
        case .recordings: return "waveform"
        case .notes: return "note.text"
        case .books: return "books.vertical"
        }
    }
    func includes(_ kind: MaterialKind) -> Bool {
        switch self {
        case .recordings: return kind == .recording
        case .notes: return kind == .note || kind == .canvas
        case .books: return kind == .book
        }
    }
}

enum Appearance: String, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: return "Системная"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct WorkspaceView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var audio: AudioController
    @ObservedObject var transcription: TranscriptionController
    @State private var section: Section? = .recordings
    @State private var selectedID: UUID?
    @State private var visibility: NavigationSplitViewVisibility = .automatic
    @State private var compact: NavigationSplitViewColumn = .content
    @State private var query = ""
    @State private var importing = false
    @State private var importAudio = false
    @State private var importingAudio = false
    @State private var favoritesOnly = false
    @State private var review = false
    @State private var browser = false
    @State private var assistantSource: RecorderCore.LibraryItem?
    @State private var cardSource: RecorderCore.LibraryItem?
    @AppStorage("liveSpeech") private var liveSpeech = false
    @AppStorage("accent") private var accent = "Индиго"
    @State private var settings = false
    @State private var transferBusy = false
    @State private var deleting: RecorderCore.LibraryItem?
    @State private var renaming: RecorderCore.LibraryItem?
    @State private var name = ""
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage("speechLocale") private var speechLocale = "ru-RU"

    private var accentColor: Color {
        switch accent {
        case "Синий": return .blue
        case "Бирюзовый": return .teal
        case "Фиолетовый": return .purple
        default: return .indigo
        }
    }

    var body: some View {
        Group {
            if let error = store.startupError {
                ContentUnavailableView {
                    Label("Не удалось открыть библиотеку", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Повторить") { if !audio.busy { store.reload() } }
                }
            } else {
                navigation
            }
        }
        .preferredColorScheme(appearance.colorScheme)
        .tint(accentColor)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.startupError == nil && (audio.busy || audio.playingID != nil) {
                TransportBar(store: store, audio: audio) { id in
                    section = .recordings
                    selectedID = id
                    compact = .detail
                }
            }
        }
        .alert("Recorder", isPresented: Binding(
            get: { store.alert != nil }, set: { if !$0 { store.alert = nil } }
        )) {
            Button("OK") { store.alert = nil }
        } message: { Text(store.alert ?? "") }
        .confirmationDialog("Удалить материал?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            if let item = deleting {
                Button("Удалить «\(item.title)»", role: .destructive) { delete(item) }
            }
        } message: { Text("Локальный файл и содержимое материала будут удалены.") }
        .alert("Переименовать", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField("Название", text: $name)
            Button("Сохранить") {
                guard let item = renaming else { return }
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty {
                    do { try store.update(item.id) { $0.title = title } }
                    catch { store.report(error) }
                }
                renaming = nil
            }
            Button("Отмена", role: .cancel) { renaming = nil }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importAudio ? [.audio] : [.pdf]) { result in
            do {
                let url = try result.get()
                if importAudio {
                    importingAudio = true
                    Task {
                        defer { importingAudio = false }
                        do { choose(try await store.importRecording(url), section: .recordings) }
                        catch { store.report(error) }
                    }
                } else { choose(try store.importPDF(url), section: .books) }
            } catch { store.report(error) }
        }
        .sheet(item: $assistantSource) { AssistantView(source: $0, store: store) }
        .sheet(item: $cardSource) { CardEditor(source: $0, store: store) }
        .fullScreenCover(isPresented: $browser) { StudyBrowser(store: store) }
        .sheet(isPresented: $review) { ReviewSession(store: store) }
        .sheet(isPresented: $settings) {
            NavigationStack {
                Form {
                    SwiftUI.Section("Внешний вид") {
                        Picker("Акцент", selection: $accent) {
                            ForEach(["Индиго", "Синий", "Бирюзовый", "Фиолетовый"], id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Тема", selection: $appearance) {
                            ForEach(Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                    SwiftUI.Section("Расшифровка речи") {
                        Toggle("Во время записи", isOn: $liveSpeech)
                        Text("Включи для обработки примерно каждые 15 секунд. При выключенном режиме расшифровку можно запустить вручную после записи.").font(.footnote)
                        Picker("Язык", selection: $speechLocale) {
                            Text("Русский").tag("ru-RU")
                            Text("English").tag("en-US")
                        }
                        Text("Только обработка на устройстве. Доступность зависит от установленного языка и модели iPhone или iPad.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ModelSettings().disabled(audio.busy || transcription.activeID != nil)
                    TransferSettings(store: store, busy: $transferBusy).disabled(audio.busy || transcription.activeID != nil || importingAudio)
                    SwiftUI.Section("Приложение") {
                        LabeledContent("Версия", value: "0.2.0 Alpha")
                        Text("Локальная библиотека • без аккаунта")
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("Настройки")
                .interactiveDismissDisabled(transferBusy)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { settings = false }.disabled(transferBusy) } }
            }
        }
        .onChange(of: section) { _, next in
            query = ""
            if let id = selectedID, let item = store.item(id), next?.includes(item.kind) != true {
                selectedID = nil
            }
        }
        .onChange(of: store.materials.map(\.id)) { _, ids in
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        }
    }

    private var navigation: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compact) {
            List(selection: $section) {
                SwiftUI.Section {
                    ForEach(Section.allCases) { entry in
                        NavigationLink(value: entry) { Label(entry.title, systemImage: entry.symbol) }
                    }
                } header: { Text("Библиотека") }
                Button { browser = true } label: { Label("Браузер", systemImage: "globe") }.buttonStyle(.plain)
                Button { review = true } label: { Label("Повторение", systemImage: "rectangle.stack") }
                    .buttonStyle(.plain)
                Button { settings = true } label: { Label("Настройки", systemImage: "gearshape") }
                    .buttonStyle(.plain)
            }
            .listStyle(.sidebar)
            .navigationTitle("Recorder")
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } content: {
            library
                .navigationSplitViewColumnWidth(min: 250, ideal: 320, max: 420)
        } detail: {
            if let id = selectedID, let item = store.item(id) {
                MaterialDetail(item: item, store: store, audio: audio, transcription: transcription,
                               speechLocale: speechLocale)
                    .id(id)
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            Menu {
                                FavoriteButton(item: item, store: store)
                                Button("Локальный ИИ", systemImage: "sparkles") { assistantSource = item }
                                    .disabled(audio.busy || transcription.activeID != nil)
                                Button("Карточки", systemImage: "rectangle.stack.badge.plus") { cardSource = item }
                                Button("Переименовать", systemImage: "pencil") { beginRename(item) }
                                if let url = store.url(for: item), store.hasAsset(item), item.kind != .canvas,
                                   item.recordingStatus != .capturing {
                                    ShareLink(item: url) { Label("Поделиться файлом", systemImage: "square.and.arrow.up") }
                                }
                                if !item.text.isEmpty {
                                    ShareLink(item: item.text) { Label("Поделиться текстом", systemImage: "doc.on.doc") }
                                }
                                Button("Удалить", systemImage: "trash", role: .destructive) { deleting = item }
                                    .disabled(item.recordingStatus == .capturing || transcription.activeID == item.id || audio.captureID == item.id)
                            } label: { Image(systemName: "ellipsis.circle") }
                            .accessibilityLabel("Действия с материалом")
                        }
                    }
            } else {
                TodayView(store: store, review: $review) { item in
                    let destination = Section.allCases.first { $0.includes(item.kind) } ?? .recordings
                    choose(item, section: destination)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var filtered: [RecorderCore.LibraryItem] {
        store.materials
            .filter { (section ?? .recordings).includes($0.kind) }
            .filter { !favoritesOnly || $0.favorite == true }
            .filter { query.isEmpty || $0.matches(query) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var library: some View {
        List(selection: $selectedID) {
            ForEach(filtered) { item in
                NavigationLink(value: item.id) {
                    MaterialRow(item: item)
                }
                .contextMenu {
                    FavoriteButton(item: item, store: store)
                    Button("Переименовать", systemImage: "pencil") { beginRename(item) }
                    Button("Удалить", systemImage: "trash", role: .destructive) { deleting = item }
                        .disabled(item.recordingStatus == .capturing || transcription.activeID == item.id || audio.captureID == item.id)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if filtered.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "Здесь пока пусто" : "Ничего не найдено",
                    systemImage: (section ?? .recordings).symbol,
                    description: Text(query.isEmpty ? "Добавь первый материал с помощью кнопки вверху." : "Попробуй другой запрос.")
                )
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск")
        .navigationTitle((section ?? .recordings).title)
        .toolbar {
            ToolbarItem(placement: .secondaryAction) {
                Menu {
                    Toggle("Только избранное", isOn: $favoritesOnly)
                    if section == .recordings {
                        Button("Импорт аудио", systemImage: "square.and.arrow.down") {
                            importAudio = true
                            importing = true
                        }.disabled(importingAudio || audio.busy)
                    }
                    Button("Браузер", systemImage: "globe") { browser = true }
                    Button("Повторение", systemImage: "rectangle.stack") { review = true }
                    Button("Настройки", systemImage: "gearshape") { settings = true }
                } label: { Label("Библиотека", systemImage: "ellipsis.circle") }
            }
            ToolbarItem(placement: .primaryAction) {
                switch section ?? .recordings {
                case .recordings:
                    Button {
                        Task {
                            if let id = await audio.start(speech: transcription, live: liveSpeech, locale: speechLocale), let item = store.item(id) { choose(item, section: .recordings) }
                        }
                    } label: { Label("Новая запись", systemImage: "record.circle") }
                        .disabled(audio.busy || transcription.activeID != nil)
                case .notes:
                    Menu {
                        Button("Текстовая заметка", systemImage: "text.cursor") { newNote(.note) }
                        Button("Рукописный лист", systemImage: "pencil.tip") { newNote(.canvas) }
                    } label: { Label("Создать", systemImage: "plus") }
                case .books:
                    Button { importAudio = false; importing = true } label: { Label("Импорт PDF", systemImage: "plus") }
                }
            }
        }
    }

    private func newNote(_ kind: MaterialKind) {
        do { choose(try store.create(kind: kind, title: kind == .canvas ? "Новый лист" : "Новая заметка"), section: .notes) }
        catch { store.report(error) }
    }

    private func choose(_ item: RecorderCore.LibraryItem, section: Section) {
        favoritesOnly = false
        self.section = section
        query = ""
        selectedID = item.id
        compact = .detail
    }

    private func beginRename(_ item: RecorderCore.LibraryItem) { name = item.title; renaming = item }

    private func delete(_ item: RecorderCore.LibraryItem) {
        guard item.recordingStatus != .capturing, audio.captureID != item.id, transcription.activeID != item.id else { return }
        if audio.playingID == item.id { audio.stopPlayback() }
        do {
            try store.remove(item.id)
            if selectedID == item.id { selectedID = nil; compact = .content }
        } catch { store.report(error) }
        deleting = nil
    }
}

struct MaterialRow: View {
    let item: RecorderCore.LibraryItem
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.title).font(.headline).lineLimit(2)
                    if item.favorite == true { Image(systemName: "star.fill").foregroundStyle(.orange).font(.caption) }
                }
                HStack(spacing: 6) {
                    Text(item.updatedAt, style: .date)
                    if item.kind == .recording {
                        Text("·")
                        Text(item.recordingStatus == .capturing ? "Запись" : formattedTime(item.duration))
                        if item.recordingStatus == .interrupted {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundStyle(.orange)
                                .accessibilityLabel("Прерванная запись")
                        }
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }
    private var symbol: String {
        switch item.kind {
        case .recording: return "waveform"
        case .note: return "doc.text"
        case .canvas: return "pencil.tip"
        case .book: return "book"
        }
    }
}

func formattedTime(_ duration: TimeInterval) -> String {
    let seconds = Int(max(0, min(duration.isFinite ? duration : 0, 1_000_000_000)))
    let hours = seconds / 3600
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, seconds / 60 % 60, seconds % 60)
        : String(format: "%d:%02d", seconds / 60, seconds % 60)
}
