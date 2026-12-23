import Combine
import Foundation
import Speech
import RecorderCore

@MainActor
final class TranscriptionController: ObservableObject {
    @Published private(set) var activeID: UUID?
    @Published private(set) var partial = ""
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var generation = UUID()
    private let store: WorkspaceStore

    init(store: WorkspaceStore) { self.store = store }

    func start(item: LibraryItem, locale: String) async {
        guard activeID == nil, item.kind == .recording,
              item.recordingStatus == .ready || item.recordingStatus == .interrupted,
              let url = store.url(for: item), store.hasAsset(item) else { return }
        generation = UUID()
        let current = generation
        activeID = item.id
        partial = ""
        let authorization = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard current == generation else { return }
        guard authorization == .authorized else {
            finish(error: TranscriptionError.permission)
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            finish(error: TranscriptionError.unavailable)
            return
        }
        self.recognizer = recognizer
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if let text { self.partial = text }
                if final, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    do { try self.store.update(item.id) { $0.text = text } }
                    catch { self.finish(error: error); return }
                    self.finish(error: nil)
                } else if let error { self.finish(error: error) }
                else if final { self.finish(error: TranscriptionError.empty) }
            }
        }
    }

    func cancel() { finish(error: nil) }

    private func finish(error: Error?) {
        // Ignore callbacks belonging to cancelled/replaced jobs.
        generation = UUID()
        task?.cancel()
        task = nil
        recognizer = nil
        activeID = nil
        partial = ""
        if let error { store.report(error) }
    }
}

enum TranscriptionError: LocalizedError {
    case permission, unavailable, empty
    var errorDescription: String? {
        switch self {
        case .permission: return "Не предоставлено разрешение на распознавание речи."
        case .unavailable: return "Для выбранного языка локальное распознавание недоступно. Облачная отправка отключена."
        case .empty: return "Разбор завершился без распознанного текста. Предыдущая расшифровка сохранена."
        }
    }
}
