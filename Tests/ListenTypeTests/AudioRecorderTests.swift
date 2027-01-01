import AVFoundation
import XCTest
@testable import ListenTypeCore

final class AudioRecorderTests: XCTestCase {
    func testExtractMonoFromNonInterleavedStereoAveragesChannels() {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4)!
        buffer.frameLength = 4
        let ch0 = buffer.floatChannelData![0]
        let ch1 = buffer.floatChannelData![1]
        for i in 0..<4 {
            ch0[i] = 0.8
            ch1[i] = 0.2
        }

        let mono = AudioRecorder.extractMono(from: buffer)
        XCTAssertEqual(mono.count, 4)
        for sample in mono {
            XCTAssertEqual(sample, 0.5, accuracy: 1e-5)
        }
    }

    func testExtractMonoFromInterleavedStereoAveragesChannels() {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 3)!
        buffer.frameLength = 3
        let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let ptr = abl[0].mData!.assumingMemoryBound(to: Float.self)
        ptr[0] = 1.0; ptr[1] = 0.0
        ptr[2] = 0.6; ptr[3] = 0.2
        ptr[4] = -0.4; ptr[5] = 0.4

        let mono = AudioRecorder.extractMono(from: buffer)
        XCTAssertEqual(mono.count, 3)
        XCTAssertEqual(mono[0], 0.5, accuracy: 1e-5)
        XCTAssertEqual(mono[1], 0.4, accuracy: 1e-5)
        XCTAssertEqual(mono[2], 0.0, accuracy: 1e-5)
    }

    func testResampleTo16kMonoPreservesDurationFor48kMono() {
        let durationSeconds = 1.0
        let srcRate = 48_000.0
        let count = Int(srcRate * durationSeconds)
        // 440 Hz sine wave
        let step: Float = 2.0 * Float.pi * 440.0 / Float(srcRate)
        let input: [Float] = (0..<count).map { i -> Float in
            sin(Float(i) * step) * 0.5
        }

        let output = AudioRecorder.resampleTo16kMono(samples: input, srcRate: srcRate, srcChannels: 1)
        // Expected ~16,000 samples (allow small converter window tolerance)
        XCTAssertGreaterThan(output.count, 15_500)
        XCTAssertLessThan(output.count, 16_600)
    }

    func testResampleTo16kMonoHandlesInterleavedStereo() {
        let srcRate = 48_000.0
        let frames = 48_000
        var interleaved = [Float](repeating: 0, count: frames * 2)
        let step: Float = 2.0 * Float.pi * 440.0 / Float(srcRate)
        for i in 0..<frames {
            let v: Float = sin(Float(i) * step) * 0.5
            interleaved[i * 2] = v
            interleaved[i * 2 + 1] = v
        }

        let output = AudioRecorder.resampleTo16kMono(samples: interleaved, srcRate: srcRate, srcChannels: 2)
        XCTAssertGreaterThan(output.count, 15_500)
        XCTAssertLessThan(output.count, 16_600)
    }

    func testNormalizedLevelSilenceAndSpeech() {
        let silence = [Float](repeating: 0, count: 512)
        XCTAssertEqual(AudioRecorder.normalizedLevel(of: silence), 0, accuracy: 1e-5)

        let loud = [Float](repeating: 0.5, count: 512)
        XCTAssertGreaterThan(AudioRecorder.normalizedLevel(of: loud), 0.7)
    }
}
