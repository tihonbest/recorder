import AVFoundation
import Combine
import LocalSpeech
import RecorderCore
import Speech

@MainActor
final class TranscriptionController: ObservableObject {
    @Published private(set) var activeID: UUID?
    @Published private(set) var partial = ""
    @Published private(set) var progress = ""
    private let store: WorkspaceStore
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var generation = UUID()
    private var requestID = UUID()
    private var timeout: Task<Void, Never>?
    private var whisperLanguage: String?
    private var offline: Task<String, Error>?
    private var preparing = false
    private var streaming = false
    private var sealed = false
    private var completed: [Cue] = []
    private var queue: [Piece] = []
    private var processed = 0
    private struct Piece {
        let url: URL
        let offset: Double
        let range: AudioSlice?
    }

    init(store: WorkspaceStore) { self.store = store }

    func beginLive(_ id: UUID, locale: String) {
        guard activeID == nil else { return }
        activeID = id
        streaming = true
        progress = "Ожидание первого фрагмента"
        let token = generation
        Task { await authorize(locale, token: token) }
    }

    func appendLive(_ id: UUID, url: URL, offset: Double) {
        guard activeID == id, streaming else { return }
        queue.append(Piece(url: url, offset: offset, range: nil))
        next()
    }

    func endLive(_ id: UUID) {
        guard activeID == id, streaming else { return }
        sealed = true
        next()
    }

    func start(item: RecorderCore.LibraryItem, locale: String) async {
        guard activeID == nil, item.kind == .recording, item.recordingStatus != .capturing,
              let url = store.url(for: item), store.hasAsset(item) else { return }
        do {
            let file = try AVAudioFile(forReading: url)
            let rate = file.processingFormat.sampleRate
            guard rate > 0, file.length > 0 else { throw AudioError.file }
            let slices = AudioSlice.plan(frames: file.length, limit: Int64(rate * 40))
            queue = slices.map { Piece(url: url, offset: Double($0.offset) / rate, range: $0) }
            activeID = item.id
            sealed = true
            await authorize(locale, token: generation)
        } catch { finish(error) }
    }

    private func authorize(_ locale: String, token: UUID) async {
        guard token == generation else { return }
        let choice = UserDefaults.standard.string(forKey: "speechBackend") ?? "auto"
        let engine = SFSpeechRecognizer(locale: Locale(identifier: locale))
        if choice == "whisper" || (choice == "auto" && (engine?.isAvailable != true || engine?.supportsOnDeviceRecognition != true)) {
            guard ModelFile.whisper.bytes > 0 else { finish(TranscriptionError.whisperMissing); return }
            whisperLanguage = locale.hasPrefix("ru") ? "ru" : "en"
            next()
            return
        }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard generation == token else { return }
        guard status == .authorized else { finish(TranscriptionError.permission); return }
        guard let engine,
              engine.isAvailable, engine.supportsOnDeviceRecognition else {
            finish(TranscriptionError.unavailable)
            return
        }
        recognizer = engine
        next()
    }

    private func next() {
        guard let id = activeID, recognizer != nil || whisperLanguage != nil, task == nil, !preparing else { return }
        guard !queue.isEmpty else {
            if !sealed { progress = "Ожидание звука"; return }
            guard !completed.isEmpty else { finish(TranscriptionError.empty); return }
            do { try persist(id); finish(nil) }
            catch { finish(error) }
            return
        }
        let piece = queue.removeFirst()
        let token = UUID()
        requestID = token
        preparing = true
        progress = streaming ? "Фрагмент \(processed + 1)" : "Фрагмент \(processed + 1) из \(processed + queue.count + 1)"
        Task {
            do {
                let buffer = try await Task.detached(priority: .utility) {
                    let file = try AVAudioFile(forReading: piece.url)
                    let count = piece.range?.count ?? file.length
                    guard count > 0, count <= Int64(UInt32.max),
                          let data = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(count))
                    else { throw AudioError.file }
                    file.framePosition = piece.range?.offset ?? 0
                    try file.read(into: data, frameCount: UInt32(count))
                    guard data.frameLength > 0 else { throw AudioError.file }
                    return data
                }.value
                guard self.requestID == token else { return }
                if let language = self.whisperLanguage {
                    let job = Task.detached(priority: .utility) {
                        try Task.checkCancellation()
                        return try OfflineSpeech.run(buffer, model: ModelFile.whisper.url, language: language)
                    }
                    self.offline = job
                    let text = try await job.value
                    guard self.requestID == token else { return }
                    self.offline = nil
                    self.preparing = false
                    self.processed += 1
                    if !text.isEmpty {
                        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
                        self.completed.append(Cue(start: piece.offset, end: piece.offset + duration, text: text))
                        if self.streaming { try self.persist(id) }
                    }
                    self.next()
                    return
                }
                guard let recognizer = self.recognizer else { throw TranscriptionError.unavailable }
                self.preparing = false
                let request = SFSpeechAudioBufferRecognitionRequest()
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = true
                let duration = Double(buffer.frameLength) / buffer.format.sampleRate
                self.task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    let text = result?.bestTranscription.formattedString ?? ""
                    let final = result?.isFinal == true
                    Task { @MainActor in
                        guard let self, self.requestID == token else { return }
                        self.partial = text
                        let ns = error as NSError?
                        let silence = ns?.domain == "kAFAssistantErrorDomain" && ns?.code == 1110
                        if final || silence {
                            self.requestID = UUID()
                            self.timeout?.cancel()
                            self.task = nil
                            self.processed += 1
                            if !text.isEmpty {
                                self.completed.append(Cue(start: piece.offset, end: piece.offset + duration, text: text))
                                if self.streaming {
                                    do { try self.persist(id) } catch { self.finish(error); return }
                                }
                            }
                            self.partial = ""
                            self.next()
                        } else if let error { self.finish(error) }
                    }
                }
                request.append(buffer)
                request.endAudio()
                self.timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(90)) } catch { return }
                    guard let self, self.requestID == token else { return }
                    self.finish(TranscriptionError.timeout)
                }
            } catch {
                if self.requestID == token { self.finish(error) }
            }
        }
    }

    private func persist(_ id: UUID) throws {
        try store.update(id) {
            $0.cues = completed
            $0.text = completed.map(\.text).joined(separator: "\n")
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ error: Error?) {
        if streaming, let id = activeID, let item = store.item(id), item.recordingStatus == .ready, store.hasAsset(item) {
            do { try store.repository.removeSegments(id) } catch { store.report(error) }
        }
        generation = UUID()
        requestID = UUID()
        timeout?.cancel()
        timeout = nil
        offline?.cancel()
        offline = nil
        whisperLanguage = nil
        task?.cancel()
        task = nil
        recognizer = nil
        queue = []
        completed = []
        processed = 0
        preparing = false
        streaming = false
        sealed = false
        partial = ""
        progress = ""
        activeID = nil
        if let error { store.report(error) }
    }
}

enum TranscriptionError: LocalizedError {
    case permission, unavailable, empty, timeout, whisperMissing
    var errorDescription: String? {
        switch self {
        case .whisperMissing: return "Нет локальной модели. Добавь Whisper BIN в настройках или выбери доступный язык Apple Speech."
        case .permission: return "Разреши распознавание речи в настройках устройства."
        case .unavailable: return "Для этого языка локальное распознавание недоступно. Облачная отправка отключена."
        case .empty: return "Речь не обнаружена. Предыдущий текст сохранён."
        case .timeout: return "Распознавание не ответило вовремя. Аудио сохранено отдельно."
        }
    }
}
