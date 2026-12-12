import AVFoundation
import AudioToolbox
import CoreAudio
import os.lock
import os.log

struct AudioInputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDeviceManager {
    /// Lists all active CoreAudio devices that have at least one input channel.
    static func inputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceIDs
        ) == noErr else {
            return []
        }

        return deviceIDs.compactMap { devID in
            guard inputChannelCount(for: devID) > 0,
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, deviceID: devID),
                  let name = stringProperty(kAudioDevicePropertyDeviceNameCFString, deviceID: devID)
            else { return nil }
            return AudioInputDevice(id: devID, uid: uid, name: name)
        }
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty else { return nil }
        return inputDevices().first(where: { $0.uid == uid })?.id
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0
        else { return 0 }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        let bufferList = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, bufferList) == noErr else {
            return 0
        }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              let cfString = value?.takeRetainedValue()
        else { return nil }
        return cfString as String
    }
}

/// Captures microphone input via AVAudioEngine tap at the hardware-native format,
/// downmixes to mono on the fly, and resamples to 16 kHz mono Float32 on stop.
final class AudioRecorder {
    private let log = Logger(subsystem: "ru.jcdesign.listentype.app", category: "audio")

    private enum State {
        case idle
        case recording(chunks: [[Float]])
    }

    private var engine = AVAudioEngine()
    private let state = OSAllocatedUnfairLock<State>(initialState: .idle)
    private var nativeSampleRate: Double = 16_000
    private var lastDeviceUID: String = ""
    private var configObserver: NSObjectProtocol?
    private var needsEngineReset = false

    /// Normalized speech level in [0, 1] emitted on audio buffers during recording.
    var onLevel: ((Float) -> Void)?

    init() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.needsEngineReset = true
        }
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    func start(deviceUID: String = "") throws {
        if needsEngineReset || deviceUID != lastDeviceUID {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
            engine = AVAudioEngine()
            needsEngineReset = false
            lastDeviceUID = deviceUID
        }

        let input = engine.inputNode
        if !deviceUID.isEmpty,
           var devID = AudioDeviceManager.deviceID(forUID: deviceUID),
           let audioUnit = input.audioUnit {
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                log.warning("Failed to set input device \(deviceUID, privacy: .public), status=\(status)")
            }
        }

        let hwFormat = input.inputFormat(forBus: 0)
        log.info("recorder.start: hw format \(hwFormat.sampleRate, format: .fixed(precision: 0))Hz ch=\(hwFormat.channelCount)")
        nativeSampleRate = hwFormat.sampleRate > 0 ? hwFormat.sampleRate : 48_000
        input.removeTap(onBus: 0) // defensive: stale tap from a previous session
        state.withLock { $0 = .recording(chunks: []) }
        input.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    /// Stops capture and returns mono 16 kHz samples. Empty array if nothing captured.
    func stop() -> [Float] {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)

        let (samples, rate) = state.withLock { s -> ([Float], Double) in
            defer { s = .idle }
            guard case .recording(let chunks) = s else { return ([], 16_000) }
            s = .idle
            return (chunks.flatMap { $0 }, self.nativeSampleRate)
        }
        guard !samples.isEmpty else { return [] }

        if abs(rate - 16_000) < 1 {
            return samples
        }
        return Self.resampleTo16kMono(samples: samples, srcRate: rate, srcChannels: 1)
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        let mono = Self.extractMono(from: buffer)
        guard !mono.isEmpty else { return }

        state.withLock { s in
            guard case .recording(var chunks) = s else { return }
            chunks.append(mono)
            s = .recording(chunks: chunks)
        }

        if let onLevel {
            onLevel(Self.normalizedLevel(of: mono))
        }
    }

    /// Extracts mono Float32 samples from either interleaved or non-interleaved PCM buffers.
    static func extractMono(from buffer: AVAudioPCMBuffer) -> [Float] {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return [] }
        let channels = max(1, Int(buffer.format.channelCount))

        if buffer.format.isInterleaved {
            let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            guard let ptr = abl.first?.mData?.assumingMemoryBound(to: Float.self) else { return [] }
            if channels == 1 {
                return Array(UnsafeBufferPointer(start: ptr, count: count))
            }
            var mono = [Float](repeating: 0, count: count)
            let inv = 1.0 / Float(channels)
            for i in 0..<count {
                var sum: Float = 0
                let base = i * channels
                for ch in 0..<channels {
                    sum += ptr[base + ch]
                }
                mono[i] = sum * inv
            }
            return mono
        }

        guard let channelData = buffer.floatChannelData else { return [] }
        if channels == 1 {
            return Array(UnsafeBufferPointer(start: channelData[0], count: count))
        }
        var mono = [Float](repeating: 0, count: count)
        let inv = 1.0 / Float(channels)
        for i in 0..<count {
            var sum: Float = 0
            for ch in 0..<channels {
                sum += channelData[ch][i]
            }
            mono[i] = sum * inv
        }
        return mono
    }

    /// Maps RMS amplitude of mono samples into [0, 1] using a speech-friendly dB range (-55 dB ... -10 dB).
    static func normalizedLevel(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        let rms = sqrt(sumSq / Float(samples.count))
        let db = 20 * log10(max(rms, 1e-6))
        return min(1, max(0, (db + 55) / 45))
    }

    /// Downmixes to mono and resamples interleaved PCM float data to 16 kHz.
    static func resampleTo16kMono(samples: [Float], srcRate: Double, srcChannels: Int) -> [Float] {
        guard srcRate > 0, srcChannels >= 1 else { return [] }
        let frameCount = samples.count / srcChannels
        guard frameCount > 0,
              let srcFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: srcRate,
                channels: AVAudioChannelCount(srcChannels),
                interleaved: false
              ),
              let dstFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: srcFormat, to: dstFormat)
        else { return [] }

        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(frameCount)) else { return [] }
        inBuffer.frameLength = AVAudioFrameCount(frameCount)
        samples.withUnsafeBufferPointer { ptr in
            for ch in 0..<srcChannels {
                for i in 0..<frameCount {
                    inBuffer.floatChannelData![ch][i] = ptr[i * srcChannels + ch]
                }
            }
        }

        let estimated = AVAudioFrameCount(Double(frameCount) * 16_000 / srcRate) + 1024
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
