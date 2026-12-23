import AVFoundation
import Foundation
import whisper

public enum OfflineSpeech {
    public enum Failure: LocalizedError {
        case input, load, recognition
        public var errorDescription: String? {
            switch self {
            case .input: return "Не удалось преобразовать звук для Whisper."
            case .load: return "Не удалось загрузить модель Whisper."
            case .recognition: return "Whisper не смог обработать фрагмент."
            }
        }
    }

    public static func run(_ buffer: AVAudioPCMBuffer, model: URL, language: String) throws -> String {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: buffer.format, to: format),
              let mono = AVAudioPCMBuffer(pcmFormat: format,
                    frameCapacity: UInt32(ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate)) + 1024)
        else { throw Failure.input }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: mono, error: &error) { _, state in
            if supplied { state.pointee = .endOfStream; return nil }
            supplied = true
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, mono.frameLength > 0, let samples = mono.floatChannelData else { throw Failure.input }
        var options = whisper_context_default_params()
        options.use_gpu = false
        guard let context = whisper_init_from_file_with_params(model.path, options) else { throw Failure.load }
        defer { whisper_free(context) }
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.print_realtime = false
        params.print_progress = false
        params.print_timestamps = false
        params.no_context = true
        params.translate = false
        let result = language.withCString { pointer in
            params.language = pointer
            return whisper_full(context, params, samples[0], Int32(mono.frameLength))
        }
        guard result == 0 else { throw Failure.recognition }
        var pieces = [String]()
        for index in 0..<whisper_full_n_segments(context) {
            if let text = whisper_full_get_segment_text(context, index) { pieces.append(String(cString: text)) }
        }
        return pieces.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
