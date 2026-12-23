import UIKit
import PDFKit
import PencilKit
import RecorderCore
import SwiftUI

struct MaterialDetail: View {
    let item: LibraryItem
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var audio: AudioController
    @ObservedObject var transcription: TranscriptionController
    let speechLocale: String

    var body: some View {
        Group {
            switch item.kind {
            case .recording:
                RecordingDetail(item: item, store: store, audio: audio, transcription: transcription, speechLocale: speechLocale)
            case .note:
                NoteEditor(item: item, store: store)
            case .canvas:
                DrawingEditor(item: item, store: store)
            case .book:
                if let url = store.url(for: item), store.hasAsset(item) {
                    BookReader(url: url)
                } else {
                    ContentUnavailableView("PDF недоступен", systemImage: "doc.badge.exclamationmark")
                }
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RecordingDetail: View {
    let item: LibraryItem
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var audio: AudioController
    @ObservedObject var transcription: TranscriptionController
    let speechLocale: String
    @State private var confirmTranscription = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.createdAt.formatted(date: .long, time: .shortened))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(formattedTime(audio.captureID == item.id ? audio.elapsed : item.duration))
                        .font(.system(size: 54, weight: .light, design: .monospaced))
                        .contentTransition(.numericText())
                        .accessibilityLabel("Длительность")
                }
                if audio.captureID == item.id {
                    Waveform(values: audio.waveform)
                    Label(audio.captureState == .finalizing ? "Сохранение" : (audio.captureState == .paused ? "Запись на паузе" : "Идёт запись"), systemImage: "mic.fill")
                        .foregroundStyle(.red)
                } else if item.recordingStatus == .capturing {
                    Label("Не удалось завершить сохранение. Файл оставлен на устройстве.", systemImage: "exclamationmark.triangle")
                    Button("Восстановить запись") { audio.retryFinalize(item) }.buttonStyle(.borderedProminent)
                } else {
                    if item.recordingStatus == .interrupted {
                        Label("Запись была прервана. Проверь сохранившееся аудио.", systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(.orange)
                    }
                    if store.hasAsset(item) {
                        Button { audio.togglePlayback(item) } label: {
                            Label(audio.playingID == item.id && audio.isPlaying ? "Пауза" : "Воспроизвести",
                                  systemImage: audio.playingID == item.id && audio.isPlaying ? "pause.fill" : "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(audio.busy)
                    } else {
                        if let parts = try? store.repository.segments(item.id), !parts.isEmpty {
                            Button("Собрать из фрагментов") { audio.retryFinalize(item) }.disabled(audio.busy)
                            ForEach(parts, id: \.self) { part in
                                ShareLink(item: part) { Label(part.lastPathComponent, systemImage: "square.and.arrow.up") }
                            }
                        }
                        Label("Аудиофайл недоступен", systemImage: "waveform.slash")
                            .foregroundStyle(.secondary)
                    }
                }
                if let markers = item.markers, !markers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(markers.indices, id: \.self) { index in
                                Button(formattedTime(markers[index]), systemImage: "bookmark.fill") {
                                    if audio.playingID != item.id { audio.togglePlayback(item) }
                                    if audio.playingID == item.id { audio.seek(markers[index]) }
                                }.buttonStyle(.bordered).disabled(audio.busy)
                            }
                        }
                    }
                }
                Divider()
                HStack {
                    Text("Расшифровка").font(.title2.weight(.semibold))
                    Spacer()
                    if transcription.activeID == item.id {
                        Button("Отменить", role: .cancel) { transcription.cancel() }
                    } else if store.hasAsset(item), item.recordingStatus != .capturing {
                        Button {
                            if item.text.isEmpty { runTranscription() } else { confirmTranscription = true }
                        } label: { Label(item.text.isEmpty ? "Распознать" : "Повторить", systemImage: "text.bubble") }
                            .disabled(audio.busy || transcription.activeID != nil)
                    }
                }
                if transcription.activeID == item.id {
                    HStack { ProgressView(); Text(transcription.progress).font(.subheadline) }
                    if !transcription.partial.isEmpty {
                        Text(transcription.partial).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                if !item.text.isEmpty {
                    TranscriptView(item: item, audio: audio)
                } else if transcription.activeID != item.id {
                    Text("Распознавание проходит на устройстве. Длинные записи обрабатываются по частям.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog("Заменить сохранённую расшифровку?", isPresented: $confirmTranscription, titleVisibility: .visible) {
            Button("Распознать заново") { runTranscription() }
        } message: {
            Text("Старый текст сохранится до успешного завершения нового распознавания.")
        }
    }

    private func runTranscription() {
        if audio.playingID != nil { audio.stopPlayback() }
        Task { await transcription.start(item: item, locale: speechLocale) }
    }
}

private struct NoteEditor: View {
    let item: LibraryItem
    @ObservedObject var store: WorkspaceStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft: String
    @State private var baseline: String
    @State private var failure: String?

    init(item: LibraryItem, store: WorkspaceStore) {
        self.item = item
        self.store = store
        _draft = State(initialValue: item.text)
        _baseline = State(initialValue: item.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(failure ?? (draft == baseline ? "Сохранено" : "Сохранение…"))
                    .font(.caption)
                    .foregroundStyle(failure == nil ? Color.secondary : Color.orange)
                Spacer()
                if draft != baseline {
                    Button("Сохранить") { save() }.font(.subheadline)
                }
            }
            TextEditor(text: $draft)
                .font(.system(.body, design: .serif))
                .scrollContentBackground(.hidden)
                .accessibilityLabel("Текст заметки")
        }
        .padding(20)
        .task(id: draft) {
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            save()
        }
        .onDisappear { save() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { save() } }
        .onChange(of: item.text) { _, next in
            if draft == baseline { draft = next; baseline = next }
        }
    }

    private func save() {
        guard draft != baseline else { return }
        guard let current = store.item(item.id) else { return }
        guard current.text == baseline else {
            failure = "Заметка изменена в другом окне. Скопируй свой текст перед выходом."
            return
        }
        do {
            try store.update(item.id) { $0.text = draft }
            baseline = draft
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

private struct BookReader: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .secondarySystemBackground
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        // The reader identity follows the book ID. Do not reload on unrelated UI updates.
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}

private struct DrawingEditor: View {
    let item: LibraryItem
    @ObservedObject var store: WorkspaceStore
    @State private var drawing: PKDrawing?
    @State private var error: String?

    var body: some View {
        Group {
            if let drawing {
                PencilCanvas(initial: drawing) { data in
                    do { try store.writeDrawing(data, id: item.id); return true }
                    catch { store.report(error); return false }
                }
            } else if let error {
                ContentUnavailableView("Не удалось открыть рисунок", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .task(id: item.id) {
            do {
                if store.hasAsset(item), let url = store.url(for: item) {
                    drawing = try PKDrawing(data: Data(contentsOf: url))
                } else {
                    drawing = PKDrawing()
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct PencilCanvas: UIViewRepresentable {
    let initial: PKDrawing
    let save: (Data) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(save: save) }

    func makeUIView(context: Context) -> AttachableCanvas {
        let view = AttachableCanvas()
        view.drawing = initial
        view.drawingPolicy = .anyInput
        view.tool = PKInkingTool(.pen, color: .label, width: 3)
        view.backgroundColor = .systemBackground
        view.alwaysBounceVertical = true
        view.contentSize = CGSize(width: 900, height: 1200)
        view.minimumZoomScale = 0.35
        view.maximumZoomScale = 3
        view.delegate = context.coordinator
        context.coordinator.canvas = view
        view.onAttach = { [weak coordinator = context.coordinator] in coordinator?.activate() }
        return view
    }

    func updateUIView(_ view: AttachableCanvas, context: Context) {}

    static func dismantleUIView(_ view: AttachableCanvas, coordinator: Coordinator) {
        coordinator.flush()
        coordinator.picker.setVisible(false, forFirstResponder: view)
        coordinator.picker.removeObserver(view)
        view.onAttach = nil
        view.delegate = nil
    }

    final class AttachableCanvas: PKCanvasView {
        var onAttach: (() -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onAttach?() }
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let picker = PKToolPicker()
        weak var canvas: PKCanvasView?
        private let save: (Data) -> Bool
        private var pending: DispatchWorkItem?
        private var dirty = false
        private var backgroundObserver: NSObjectProtocol?

        init(save: @escaping (Data) -> Bool) {
            self.save = save
            super.init()
            backgroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.flush() }
        }

        deinit {
            pending?.cancel()
            if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        }

        func activate() {
            guard let canvas else { return }
            picker.addObserver(canvas)
            picker.setVisible(true, forFirstResponder: canvas)
            canvas.becomeFirstResponder()
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            dirty = true
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.flush() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) { flush() }

        func flush() {
            pending?.cancel()
            pending = nil
            guard dirty, let canvas else { return }
            if save(canvas.drawing.dataRepresentation()) { dirty = false }
        }
    }
}
