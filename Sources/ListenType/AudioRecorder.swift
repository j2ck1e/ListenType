import AVFoundation
import os.lock

/// Captures microphone input via AVAudioEngine tap at the hardware-native format,
/// then resamples to 16 kHz mono Float32 on stop.
/// Note: installTap on inputNode must use the native format — requesting another
/// sample rate raises an Objective-C NSException (uncatchable from Swift, aborts).
final class AudioRecorder {
    private enum State {
        case idle
        case recording(chunks: [[Float]], channels: Int)
    }

    private let engine = AVAudioEngine()
    private let state = OSAllocatedUnfairLock<State>(initialState: .idle)
    private var nativeSampleRate: Double = 16_000

    func start() throws {
        trace("recorder.start: begin")
        let input = engine.inputNode
        let hwFormat = input.inputFormat(forBus: 0)
        trace("recorder.start: hw format \(hwFormat.sampleRate)Hz ch=\(hwFormat.channelCount)")
        nativeSampleRate = hwFormat.sampleRate > 0 ? hwFormat.sampleRate : 48_000
        engine.inputNode.removeTap(onBus: 0) // defensive: stale tap from a previous crashed session
        state.withLock { $0 = .recording(chunks: [], channels: max(1, Int(hwFormat.channelCount))) }
        input.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        try engine.start()
        trace("recorder.start: engine running")
    }

    /// Stops capture and returns mono 16 kHz samples. Empty array if nothing captured.
    func stop() -> [Float] {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)

        let (samples, channels, rate) = state.withLock { s -> ([Float], Int, Double) in
            defer { s = .idle }
            guard case .recording(let chunks, let ch) = s else { return ([], 1, 16_000) }
            s = .idle
            return (chunks.flatMap { $0 }, max(1, ch), self.nativeSampleRate)
        }
        guard !samples.isEmpty else { return [] }

        if abs(rate - 16_000) < 1 && channels == 1 {
            return samples
        }
        return Self.resampleTo16kMono(samples: samples, srcRate: rate, srcChannels: channels)
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        let slice = Array(UnsafeBufferPointer(start: channel, count: count))
        state.withLock { s in
            guard case .recording(var chunks, let ch) = s else { return }
            chunks.append(slice)
            s = .recording(chunks: chunks, channels: ch)
        }
    }

    /// Downmixes to mono and resamples arbitrary PCM float data to 16 kHz.
    static func resampleTo16kMono(samples: [Float], srcRate: Double, srcChannels: Int) -> [Float] {
        guard srcRate > 0, !samples.isEmpty,
              let srcFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: srcRate,
                channels: AVAudioChannelCount(srcChannels),
                interleaved: false
              ),
              let dstFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: srcFormat, to: dstFormat)
        else { return [] }

        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(samples.count / srcChannels)) else { return [] }
        inBuffer.frameLength = AVAudioFrameCount(samples.count / srcChannels)
        samples.withUnsafeBufferPointer { ptr in
            for ch in 0..<srcChannels {
                for i in 0..<inBuffer.frameLength {
                    inBuffer.floatChannelData![ch][Int(i)] = ptr[Int(i) * srcChannels + ch]
                }
            }
        }

        let estimated = AVAudioFrameCount(Double(samples.count) * 16_000 / srcRate / Double(srcChannels)) + 1024
        // The converter is streaming: it buffers a filter window of the tail until
        // "future" input arrives. Feed zero-padding after the real data to flush it.
        guard let zeroBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: 4096) else { return [] }
        zeroBuffer.frameLength = 4096

        var result: [Float] = []
        var phase = 0
        var error: NSError?
        var dryRounds = 0
        while true {
            guard let chunkBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: estimated) else { break }
            let status = converter.convert(to: chunkBuf, error: &error) { _, statusPtr in
                switch phase {
                case 0:
                    phase = 1
                    statusPtr.pointee = .haveData
                    return inBuffer
                case 1, 2, 3:
                    phase += 1
                    statusPtr.pointee = .haveData
                    return zeroBuffer
                default:
                    statusPtr.pointee = .noDataNow
                    return nil
                }
            }
            if error != nil && status == .error { break }
            let got = Int(chunkBuf.frameLength)
            if got > 0, let dst = chunkBuf.floatChannelData?[0] {
                result.append(contentsOf: UnsafeBufferPointer(start: dst, count: got))
                dryRounds = 0
            } else {
                dryRounds += 1
                if status == .endOfStream || dryRounds >= 16 { break }
            }
        }
        while let last = result.last, abs(last) < 1e-5 { result.removeLast() }
        return result
    }
}
