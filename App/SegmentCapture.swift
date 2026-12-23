import AVFoundation
import Foundation
import RecorderCore

/// The tap only copies samples. File creation, conversion and metering run on one serial queue.
final class SegmentCapture {
    private let queue = DispatchQueue(label: "Recorder.capture", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private let folder: URL
    private let limit: Double
    private let onMeter: (Double, Double) -> Void
    private let onPart: (URL, Double) -> Void
    private let onError: (Error) -> Void
    private var output: AVAudioFile?
    private var seconds = 0.0
    private var startTime = 0.0
    private var index = 0
    private var closed = false
    private var failed = false
    private let capacity = DispatchSemaphore(value: 64)
    private var installed = false

    init(folder: URL, live: Bool, meter: @escaping (Double, Double) -> Void,
         part: @escaping (URL, Double) -> Void, error: @escaping (Error) -> Void) {
        self.folder = folder
        limit = live ? 15 : 120
        onMeter = meter
        onPart = part
        onError = error
    }

    func start() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { throw AudioError.start }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.enqueue(buffer)
        }
        installed = true
        engine.prepare()
        do { try engine.start() }
        catch { shutdown(); throw error }
    }

    func pause() { engine.pause() }
    func resume() throws { try engine.start() }

    private func shutdown() {
        engine.stop()
        if installed { engine.inputNode.removeTap(onBus: 0); installed = false }
    }

    func finish() async -> Bool {
        shutdown()
        return await withCheckedContinuation { continuation in
            queue.async {
                self.closed = true
                self.closePart()
                continuation.resume(returning: self.failed)
            }
        }
    }

    private func enqueue(_ buffer: AVAudioPCMBuffer) {
        let frames = buffer.frameLength
        guard frames > 0 else { return }
        guard capacity.wait(timeout: .now()) == .success else {
            queue.async { self.fail(AudioError.overload) }
            return
        }
        guard let samples = buffer.floatChannelData,
              let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let target = copy.floatChannelData else {
            capacity.signal()
            queue.async { self.fail(AudioError.file) }
            return
        }
        copy.frameLength = frames
        target[0].update(from: samples[0], count: Int(frames))
        queue.async {
            defer { self.capacity.signal() }
            guard !self.failed && !self.closed else { return }
            do { try self.append(copy) } catch { self.fail(error) }
        }
    }

    private func fail(_ error: Error) {
        guard !failed && !closed else { return }
        failed = true
        onError(error)
    }

    private func append(_ buffer: AVAudioPCMBuffer) throws {
        let rate = buffer.format.sampleRate
        if let file = output, file.processingFormat.sampleRate != rate { throw AudioError.route }
        if output == nil {
            let url = folder.appendingPathComponent(String(format: "%08d.caf", index))
            guard !FileManager.default.fileExists(atPath: url.path) else { throw RepositoryError.assetExists }
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
            output = try AVAudioFile(forWriting: url, settings: settings)
            index += 1
        }
        guard let output else { throw AudioError.file }
        try output.write(from: buffer)
        seconds += Double(buffer.frameLength) / rate
        var sum = 0.0
        if let data = buffer.floatChannelData {
            for i in 0..<Int(buffer.frameLength) {
                let value = Double(data[0][i])
                sum += value * value
            }
        }
        let rms = sqrt(sum / Double(buffer.frameLength))
        onMeter(seconds, min(1, max(0, (20 * log10(max(rms, 0.00001)) + 60) / 60)))
        if seconds - startTime >= limit { closePart() }
    }

    private func closePart() {
        guard let url = output?.url else { return }
        output = nil
        if seconds > startTime { onPart(url, startTime) }
        startTime = seconds
    }
}

enum AudioAssembler {
    /// Publish only a fully closed and playable file. Original chunks survive any error.
    static func merge(_ pieces: [URL], into target: URL) throws -> Double {
        guard !pieces.isEmpty else { throw AudioError.file }
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            let existing = try AVAudioPlayer(contentsOf: target)
            guard existing.duration > 0 else { throw AudioError.file }
            return existing.duration
        }
        let temporary = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? fm.removeItem(at: temporary) }
        var writer: AVAudioFile?
        var seconds = 0.0
        for url in pieces {
            let input = try AVAudioFile(forReading: url)
            let format = input.processingFormat
            guard input.length > 0 else { throw AudioError.file }
            if writer == nil {
                writer = try AVAudioFile(forWriting: temporary, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                    AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: 96000])
            }
            guard let sink = writer, sink.processingFormat.isEqual(format),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384) else { throw AudioError.route }
            while input.framePosition < input.length {
                try input.read(into: buffer)
                guard buffer.frameLength > 0 else { throw AudioError.file }
                try sink.write(from: buffer)
                seconds += Double(buffer.frameLength) / format.sampleRate
            }
        }
        writer = nil
        let duration = try AVAudioPlayer(contentsOf: temporary).duration
        guard duration > 0, abs(duration - seconds) < 0.25 else { throw AudioError.file }
        try fm.moveItem(at: temporary, to: target)
        return duration
    }
}
