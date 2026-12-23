import AVFoundation
import Combine
import Foundation
import RecorderCore

@MainActor
final class AudioController: NSObject, ObservableObject {
    enum CaptureState: Equatable { case idle, requesting, recording, paused, finalizing }
    @Published private(set) var captureState: CaptureState = .idle
    @Published private(set) var captureID: UUID?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var level: Double = 0
    @Published private(set) var playingID: UUID?
    @Published private(set) var playbackTime: TimeInterval = 0
    @Published private(set) var playbackDuration: TimeInterval = 0
    @Published private(set) var isPlaying = false

    private let store: WorkspaceStore
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: AnyCancellable?
    private var interruption: AnyCancellable?

    init(store: WorkspaceStore) {
        self.store = store
        super.init()
        timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.tick() }
        interruption = NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notice in self?.handleInterruption(notice) }
    }

    var busy: Bool { captureState != .idle }

    func start() async -> UUID? {
        guard captureState == .idle else { return nil }
        stopPlayback()
        captureState = .requesting
        guard await AVAudioApplication.requestRecordPermission() else {
            captureState = .idle
            store.report(AudioError.permission)
            return nil
        }
        guard !Task.isCancelled else { captureState = .idle; return nil }
        var pending: LibraryItem?
        do {
            let title = "Запись " + Date().formatted(date: .abbreviated, time: .shortened)
            let item = try store.create(kind: .recording, title: title)
            pending = item
            guard let url = store.url(for: item) else { throw AudioError.file }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            let recording = try AVAudioRecorder(url: url, settings: settings)
            recording.isMeteringEnabled = true
            guard recording.prepareToRecord(), recording.record() else { throw AudioError.start }
            recorder = recording
            captureID = item.id
            elapsed = 0
            level = 0
            captureState = .recording
            return item.id
        } catch {
            if let pending {
                // Keep any partially written bytes: never silently delete an attempted recording.
                do { try store.finishRecording(pending.id, duration: 0, interrupted: true) }
                catch { store.report(error) }
            }
            deactivate()
            captureState = .idle
            store.report(error)
            return nil
        }
    }

    func pause() {
        guard captureState == .recording, let recorder else { return }
        elapsed = max(elapsed, recorder.currentTime)
        recorder.pause()
        level = 0
        captureState = .paused
    }

    func resume() {
        guard captureState == .paused, let recorder else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            guard recorder.record() else { throw AudioError.start }
            captureState = .recording
        } catch {
            store.report(error)
        }
    }

    func stop(interrupted: Bool = false) {
        guard let recorder, let id = captureID else { return }
        elapsed = max(elapsed, recorder.currentTime)
        captureState = .finalizing
        recorder.stop()
        // Read the finalized container duration, not only a timer.
        let measured = (try? AVAudioPlayer(contentsOf: recorder.url))?.duration
        let duration = measured ?? elapsed
        self.recorder = nil
        captureID = nil
        level = 0
        deactivate()
        captureState = .idle
        do { try store.finishRecording(id, duration: duration, interrupted: interrupted || measured == nil) }
        catch { store.report(error) }
    }

    func retryFinalize(_ item: LibraryItem) {
        guard !busy, item.recordingStatus == .capturing else { return }
        let duration = store.url(for: item).flatMap { try? AVAudioPlayer(contentsOf: $0).duration } ?? 0
        do { try store.finishRecording(item.id, duration: duration, interrupted: true) }
        catch { store.report(error) }
    }

    func togglePlayback(_ item: LibraryItem) {
        guard !busy else { store.report(AudioError.busy); return }
        if playingID == item.id, let player {
            if player.isPlaying { player.pause(); isPlaying = false; deactivate() }
            else {
                do {
                    try activatePlayback()
                    guard player.play() else { throw AudioError.playback }
                    isPlaying = true
                } catch { stopPlayback(); store.report(error) }
            }
            return
        }
        stopPlayback()
        do {
            guard let url = store.url(for: item) else { throw AudioError.file }
            try activatePlayback()
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            guard newPlayer.prepareToPlay(), newPlayer.play() else { throw AudioError.playback }
            player = newPlayer
            playingID = item.id
            playbackDuration = newPlayer.duration
            playbackTime = 0
            isPlaying = true
        } catch { stopPlayback(); store.report(error) }
    }

    func seek(_ value: TimeInterval) {
        guard let player, value.isFinite else { return }
        player.currentTime = min(max(0, value), player.duration)
        playbackTime = player.currentTime
    }

    func stopPlayback() {
        let hadPlayer = player != nil
        player?.stop()
        player = nil
        playingID = nil
        playbackTime = 0
        playbackDuration = 0
        isPlaying = false
        if hadPlayer && !busy { deactivate() }
    }

    private func activatePlayback() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
    }

    private func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func tick() {
        if let recorder, captureState == .recording {
            guard recorder.isRecording else { stop(interrupted: true); return }
            recorder.updateMeters()
            elapsed = max(elapsed, recorder.currentTime)
            level = min(1, max(0, (Double(recorder.averagePower(forChannel: 0)) + 60) / 60))
        }
        if let player, isPlaying {
            if player.isPlaying { playbackTime = player.currentTime }
            else { stopPlayback() }
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw), type == .began else { return }
        if captureState == .recording { pause() }
        if isPlaying { player?.pause(); isPlaying = false }
    }
}

enum AudioError: LocalizedError {
    case permission, file, start, playback, busy
    var errorDescription: String? {
        switch self {
        case .permission: return "Разреши доступ к микрофону в настройках iOS."
        case .file: return "Аудиофайл недоступен."
        case .start: return "Не удалось начать запись."
        case .playback: return "Не удалось воспроизвести запись."
        case .busy: return "Сначала заверши текущую запись."
        }
    }
}
