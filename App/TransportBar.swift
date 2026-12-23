import RecorderCore
import SwiftUI

struct TransportBar: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var audio: AudioController
    let open: (UUID) -> Void

    var body: some View {
        VStack(spacing: 8) {
            if audio.busy {
                HStack(spacing: 14) {
                    Image(systemName: audio.captureState == .recording ? "waveform.circle.fill" : "waveform.circle")
                        .foregroundStyle(.red)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(status).font(.subheadline.weight(.semibold))
                        Text(formattedTime(audio.elapsed)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if audio.captureState == .recording || audio.captureState == .paused {
                        Button { audio.marker() } label: { Image(systemName: "bookmark") }
                            .accessibilityLabel("Отметить время")
                        Button {
                            if audio.captureState == .recording { audio.pause() } else { audio.resume() }
                        } label: {
                            Image(systemName: audio.captureState == .recording ? "pause.fill" : "play.fill")
                        }
                        .accessibilityLabel(audio.captureState == .recording ? "Пауза записи" : "Продолжить запись")
                        Button { audio.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                            .tint(.red)
                            .accessibilityLabel("Завершить запись")
                    } else { ProgressView() }
                }
                ProgressView(value: audio.level)
                    .tint(.red)
                    .accessibilityLabel("Уровень микрофона")
            } else if let id = audio.playingID, let item = store.item(id) {
                HStack {
                    Button { open(id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).lineLimit(1).font(.subheadline.weight(.semibold))
                            Text(formattedTime(audio.playbackTime) + " / " + formattedTime(audio.playbackDuration))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                    Spacer()
                    Button { audio.togglePlayback(item) } label: {
                        Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                    }.accessibilityLabel(audio.isPlaying ? "Пауза" : "Воспроизвести")
                    Button { audio.stopPlayback() } label: { Image(systemName: "xmark.circle").font(.title3) }
                        .accessibilityLabel("Закрыть плеер")
                }
                Slider(value: Binding(get: { audio.playbackTime }, set: { audio.seek($0) }), in: 0...max(audio.playbackDuration, 0.1))
                    .accessibilityLabel("Позиция воспроизведения")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    var status: String {
        switch audio.captureState {
        case .requesting: return "Подготовка микрофона"
        case .recording: return "Идёт запись"
        case .paused: return "Запись на паузе"
        case .finalizing: return "Сохранение"
        case .idle: return ""
        }
    }
}
