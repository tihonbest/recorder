import AVFoundation
import UIKit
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
    @Published private(set) var waveform: [Double] = []
    private var recorder: SegmentCapture?
    private weak var speech: TranscriptionController?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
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

    func start(speech: TranscriptionController, live: Bool, locale: String) async -> UUID? {
        guard captureState == .idle, speech.activeID == nil else { return nil }
        stopPlayback()
        captureState = .requesting
        guard await AVAudioApplication.requestRecordPermission() else {
            captureState = .idle
            store.report(AudioError.permission)
            return nil
        }
        guard !Task.isCancelled else { captureState = .idle; return nil }
        var pending: RecorderCore.LibraryItem?
        do {
            let title = "Запись " + Date().formatted(date: .abbreviated, time: .shortened)
            let item = try store.create(kind: .recording, title: title)
            pending = item
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let id = item.id
            self.speech = speech
            let capture = SegmentCapture(folder: store.repository.partsDirectory(id), live: live) { [weak self] time, value in
                Task { @MainActor in
                    guard let self, self.captureID == id else { return }
                    self.elapsed = time
                    self.level = value
                    self.waveform = Array((self.waveform + [value]).suffix(64))
                }
            } part: { [weak speech] url, offset in
                guard live else { return }
                DispatchQueue.main.async { speech?.appendLive(id, url: url, offset: offset) }
            } error: { [weak self] error in
                Task { @MainActor in
                    guard let self, self.captureID == id else { return }
                    self.store.report(error)
                    self.stop(interrupted: true)
                }
            }
            try capture.start()
            recorder = capture
            captureID = id
            elapsed = 0
            level = 0
            waveform = []
            captureState = .recording
            if live { speech.beginLive(id, locale: locale) }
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
        recorder.pause()
        level = 0
        captureState = .paused
    }

    func resume() {
        guard captureState == .paused, let recorder else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try recorder.resume()
            captureState = .recording
        } catch {
            store.report(error)
        }
    }

    func stop(interrupted: Bool = false) {
        guard let recorder, let id = captureID, captureState != .finalizing else { return }
        captureState = .finalizing
        beginBackgroundSave()
        Task {
            let failed = await recorder.finish()
            self.recorder = nil
            self.speech?.endLive(id)
            self.deactivate()
            await self.assemble(id, interrupted: interrupted || failed)
        }
    }

    private func beginBackgroundSave() {
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish audio") { [weak self] in
            Task { @MainActor in self?.endBackgroundSave() }
        }
    }

    private func endBackgroundSave() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func assemble(_ id: UUID, interrupted: Bool) async {
        defer {
            captureID = nil
            captureState = .idle
            level = 0
            endBackgroundSave()
        }
        do {
            guard let item = store.item(id), let target = store.url(for: item) else { throw AudioError.file }
            let parts = try store.repository.segments(id)
            let duration = try await Task.detached(priority: .userInitiated) {
                try AudioAssembler.merge(parts, into: target)
            }.value
            try store.finishRecording(id, duration: duration, interrupted: interrupted)
            if speech?.activeID != id { try store.repository.removeSegments(id) }
        } catch {
            if store.item(id)?.recordingStatus == .capturing {
                try? store.finishRecording(id, duration: elapsed, interrupted: true)
            }
            store.report(error)
        }
    }

    func retryFinalize(_ item: RecorderCore.LibraryItem) {
        guard !busy, speech?.activeID != item.id else { return }
        stopPlayback()
        captureState = .finalizing
        captureID = item.id
        elapsed = item.duration
        beginBackgroundSave()
        Task { await assemble(item.id, interrupted: true) }
    }

    func marker() {
        guard let id = captureID, captureState == .recording || captureState == .paused else { return }
        do { try store.update(id) { $0.markers = ($0.markers ?? []) + [elapsed] } }
        catch { store.report(error) }
    }

    func togglePlayback(_ item: RecorderCore.LibraryItem) {
        guard !busy else { store.report(AudioError.busy); return }
        if playingID == item.id, let player {
            if player.isPlaying { player.pause(); isPlaying = false; deactivate() }
            else {
                do {
                    try activatePlayback()
                    guard player.play() else { throw AudioError.playback }
                    isPlaying = true
                } catch { stopPlayback(); deactivate(); store.report(error) }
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
        } catch { stopPlayback(); deactivate(); store.report(error) }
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
    case permission, file, start, playback, busy, overload, route
    var errorDescription: String? {
        switch self {
        case .permission: return "Разреши доступ к микрофону в настройках iOS."
        case .file: return "Аудиофайл недоступен."
        case .start: return "Не удалось начать запись."
        case .playback: return "Не удалось воспроизвести запись."
        case .overload: return "Устройство не успевает сохранять звук. Запись остановлена."
        case .route: return "Формат звука изменился. Исходные фрагменты сохранены."
        case .busy: return "Сначала заверши текущую запись."
        }
    }
}
