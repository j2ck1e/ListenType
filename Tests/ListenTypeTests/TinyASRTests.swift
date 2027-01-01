import XCTest
import zlib
@testable import ListenTypeCore

final class TinyASRTests: XCTestCase {
    func testWordParserJoinsWordsAndRespectsJoinFlag() {
        let json = """
        [
          {"text":"Привет","start":0.1,"end":0.4},
          {"text":",","start":0.4,"end":0.45,"join":true},
          {"text":"мир","start":0.5,"end":0.8},
          {"text":"!","start":0.8,"end":0.85,"join":true}
        ]
        """
        let words = TinyASRWordParser.parseWords(from: json)
        XCTAssertEqual(words.count, 4)
        XCTAssertEqual(TinyASRWordParser.joinWords(words), "Привет, мир!")
    }

    func testWordParserHandlesParagraphBreaksAndInvalidJSON() {
        let json = """
        [
          {"text":"Первая строка.","start":0.0,"end":1.0},
          {"text":"\\n\\n","start":1.0,"end":1.0,"join":true},
          {"text":"Вторая строка.","start":1.1,"end":2.0}
        ]
        """
        let words = TinyASRWordParser.parseWords(from: json)
        XCTAssertEqual(TinyASRWordParser.joinWords(words), "Первая строка.\n\nВторая строка.")
        XCTAssertTrue(TinyASRWordParser.parseWords(from: "not json").isEmpty)
    }

    func testGzipDecompressorRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("listentype-gzip-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let payload = Data(String(repeating: "Привет, TinyASR! Hello world 12345.\n", count: 500).utf8)
        let gzURL = tmpDir.appendingPathComponent("sample.gz")
        let outURL = tmpDir.appendingPathComponent("sample.txt")

        guard let gz = gzopen(gzURL.path, "wb") else {
            XCTFail("gzopen failed")
            return
        }
        payload.withUnsafeBytes { raw in
            _ = gzwrite(gz, raw.baseAddress, UInt32(raw.count))
        }
        gzclose(gz)

        try GzipDecompressor.decompress(source: gzURL, destination: outURL)
        let restored = try Data(contentsOf: outURL)
        XCTAssertEqual(restored, payload)
    }

    func testTinyASRModelSpecsIncludeASRAndVADAndLID() {
        let specs = WhisperModel.tinyASR.downloadSpecs
        XCTAssertEqual(specs.count, 3)
        XCTAssertTrue(specs.allSatisfy(\.isGzipped))
        XCTAssertEqual(specs.map(\.destinationURL.lastPathComponent), [
            "en-ru-uk.tzf",
            "silero_vad.onnx",
            "tinylid.bin",
        ])
    }

    func testLiveTinyASRDownloadTranscribeAndDelete() async throws {
        guard ProcessInfo.processInfo.environment["LISTENTYPE_LIVE_TINYASR_TEST"] == "1" else {
            throw XCTSkip("Set LISTENTYPE_LIVE_TINYASR_TEST=1 to run live TinyASR integration test")
        }

        let wavPath = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Vendor/whisper.cpp/samples/jfk.wav")
        let wavData = try Data(contentsOf: wavPath)
        XCTAssertGreaterThan(wavData.count, 44)
        // Standard 16 kHz 16-bit PCM mono WAV (44-byte header)
        let pcmCount = (wavData.count - 44) / 2
        var samples = [Float](repeating: 0, count: pcmCount)
        wavData.withUnsafeBytes { raw in
            let ptr = raw.baseAddress!.advanced(by: 44).assumingMemoryBound(to: Int16.self)
            for i in 0..<pcmCount {
                samples[i] = Float(Int16(littleEndian: ptr[i])) / 32768.0
            }
        }

        if !WhisperModel.tinyASR.isDownloadedInSupport {
            let exp = expectation(description: "download tinyasr")
            var downloadError: Error?
            ModelDownloader.shared.download(.tinyASR) { result in
                if case .failure(let err) = result { downloadError = err }
                exp.fulfill()
            }
            await fulfillment(of: [exp], timeout: 180)
            if let downloadError { throw downloadError }
        }

        XCTAssertTrue(WhisperModel.tinyASR.isDownloadedInSupport)
        XCTAssertNotNil(WhisperModel.tinyASR.downloadedSizeBytes)

        try Transcriber.shared.loadModel(.tinyASR)
        XCTAssertTrue(Transcriber.shared.isLoaded)
        XCTAssertEqual(Transcriber.shared.loadedModel, .tinyASR)

        let textEn = try await Transcriber.shared.transcribe(samples: samples, language: "en")
        print("TinyASR [en]: \(textEn)")
        XCTAssertTrue(textEn.lowercased().contains("fellow americans"), "Unexpected en output: \(textEn)")

        let textAuto = try await Transcriber.shared.transcribe(samples: samples, language: "auto")
        print("TinyASR [auto]: \(textAuto)")
        XCTAssertTrue(textAuto.lowercased().contains("fellow americans"), "Unexpected auto output: \(textAuto)")

        // Verify deletion & unloading when requested
        if ProcessInfo.processInfo.environment["LISTENTYPE_LIVE_DELETE_TEST"] == "1" {
            Transcriber.shared.unloadModel()
            XCTAssertFalse(Transcriber.shared.isLoaded)
            try ModelDownloader.shared.deleteDownloaded(.tinyASR)
            XCTAssertFalse(WhisperModel.tinyASR.isDownloadedInSupport)
        }
    }
}
