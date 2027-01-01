import Foundation
import os.lock
import os.log
import TinyASRC
import WhisperC

/// Local speech-to-text supporting both whisper.cpp (Metal GPU) and Telegram TinyASR (CPU INT4 Zipformer).
final class Transcriber {
    static let shared = Transcriber()

    private let log = Logger(subsystem: "ru.jcdesign.listentype.app", category: "transcriber")

    private struct State {
        var loadedModel: WhisperModel?
        var whisperContext: OpaquePointer?
        var whisperPath: String = ""
        var tinyASRModels: OpaquePointer?
        var tinyLIDModel: OpaquePointer?
        var tinyASRDir: String = ""
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    /// Loads (or switches to) the given model. Blocks; call from background.
    func loadModel(_ model: WhisperModel) throws {
        switch model.engine {
        case .whisper:
            guard let url = model.resolvedURL else {
                throw TranscriberError.modelMissing(model.shortName)
            }
            try loadWhisperModel(model: model, path: url.path)
        case .tinyASR:
            guard let dir = model.resolvedURL else {
                throw TranscriberError.modelMissing(model.shortName)
            }
            try loadTinyASRModel(model: model, directory: dir)
        }
    }

    /// Loads a raw whisper.cpp model file by path (used for direct loading/tests).
    func loadModel(path: String) throws {
        try loadWhisperModel(model: .small, path: path)
    }

    /// Unloads any currently loaded model and frees native memory.
    func unloadModel() {
        lock.withLock { state in
            freeCurrentContexts(&state)
        }
        log.info("Unloaded speech model")
    }

    var isLoaded: Bool {
        lock.withLock { $0.whisperContext != nil || $0.tinyASRModels != nil }
    }

    var loadedModel: WhisperModel? {
        lock.withLock { $0.loadedModel }
    }

    func transcribe(samples: [Float], language: String?) async throws -> String {
        let languageCopy = (language?.isEmpty == false && language != "auto") ? language : nil
        return try await Task.detached(priority: .userInitiated) {
            try self.transcribeSync(samples: samples, language: languageCopy)
        }.value
    }

    // MARK: - Private Loading

    private func freeCurrentContexts(_ state: inout State) {
        if let ctx = state.whisperContext {
            whisper_free(ctx)
            state.whisperContext = nil
            state.whisperPath = ""
        }
        if let models = state.tinyASRModels {
            tinyasr_free(models)
            state.tinyASRModels = nil
            state.tinyASRDir = ""
        }
        if let lid = state.tinyLIDModel {
            tinylid_free(lid)
            state.tinyLIDModel = nil
        }
        state.loadedModel = nil
    }

    private func loadWhisperModel(model: WhisperModel, path: String) throws {
        try lock.withLock { state in
            if state.whisperContext != nil, path == state.whisperPath {
                state.loadedModel = model
                return
            }
            freeCurrentContexts(&state)
            var params = whisper_context_default_params()
            params.use_gpu = true
            params.flash_attn = true
            guard let ctx = whisper_init_from_file_with_params(path, params) else {
                throw TranscriberError.modelLoad(path)
            }
            state.whisperContext = ctx
            state.whisperPath = path
            state.loadedModel = model
            log.info("Loaded Whisper model: \(URL(fileURLWithPath: path).lastPathComponent, privacy: .public)")
        }
    }

    private func loadTinyASRModel(model: WhisperModel, directory: URL) throws {
        let asrURL = directory.appendingPathComponent("en-ru-uk.tzf", isDirectory: false)
        let vadURL = directory.appendingPathComponent("silero_vad.onnx", isDirectory: false)
        let lidURL = directory.appendingPathComponent("tinylid.bin", isDirectory: false)

        try lock.withLock { state in
            if state.tinyASRModels != nil, directory.path == state.tinyASRDir {
                state.loadedModel = model
                return
            }
            freeCurrentContexts(&state)

            var errBuf = [CChar](repeating: 0, count: 512)
            guard let models = tinyasr_load_file(asrURL.path, vadURL.path, &errBuf, errBuf.count) else {
                let reason = String(cString: errBuf)
                throw TranscriberError.tinyASRLoad(reason.isEmpty ? asrURL.lastPathComponent : reason)
            }

            let threads = Self.optimalPerformanceThreads()
            tinyasr_set_threads(models, threads)

            var lidModel: OpaquePointer?
            if let lidData = try? Data(contentsOf: lidURL), !lidData.isEmpty {
                lidModel = lidData.withUnsafeBytes { ptr -> OpaquePointer? in
                    guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
                    return tinylid_load(base, lidData.count)
                }
                if let lidModel {
                    if let vadData = try? Data(contentsOf: vadURL), !vadData.isEmpty {
                        vadData.withUnsafeBytes { ptr in
                            if let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                                _ = tinylid_set_vad(lidModel, base, vadData.count)
                            }
                        }
                    }
                    tinylid_set_threads(lidModel, threads)
                }
            }

            state.tinyASRModels = models
            state.tinyLIDModel = lidModel
            state.tinyASRDir = directory.path
            state.loadedModel = model
            log.info("Loaded TinyASR model (threads=\(threads), tinylid=\(lidModel != nil))")
        }
    }

    private static func optimalPerformanceThreads() -> UInt32 {
        var perfCores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &perfCores, &size, nil, 0) == 0, perfCores > 0 {
            return UInt32(min(max(Int(perfCores), 2), 8))
        }
        return UInt32(min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 2), 8))
    }

    // MARK: - Private Transcription

    private func transcribeSync(samples: [Float], language: String?) throws -> String {
        return try lock.withLock { state in
            if let ctx = state.whisperContext {
                return try transcribeWhisper(ctx: ctx, samples: samples, language: language)
            }
            if let models = state.tinyASRModels {
                return try transcribeTinyASR(models: models, lid: state.tinyLIDModel, samples: samples, language: language)
            }
            throw TranscriberError.notLoaded
        }
    }

    private func transcribeWhisper(ctx: OpaquePointer, samples: [Float], language: String?) throws -> String {
        log.info("whisper: lang=\(language ?? "auto", privacy: .public), samples=\(samples.count)")
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
        params.print_progress = false
        params.print_special = false
        params.print_realtime = false
        params.print_timestamps = false
        params.no_context = true
        params.single_segment = false

        var langPtr: UnsafeMutablePointer<CChar>?
        defer { free(langPtr) }
        if let language {
            langPtr = strdup(language)
            params.language = UnsafePointer(langPtr)
        } else {
            params.language = nil
        }

        let result = samples.withUnsafeBufferPointer { buf in
            whisper_full(ctx, params, buf.baseAddress, Int32(buf.count))
        }
        guard result == 0 else { throw TranscriberError.recognition(result) }

        var text = ""
        let n = whisper_full_n_segments(ctx)
        for i in 0..<n {
            text += String(cString: whisper_full_get_segment_text(ctx, i))
        }
        log.debug("whisper raw output chars=\(text.count), text=\(text, privacy: .private)")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func transcribeTinyASR(
        models: OpaquePointer,
        lid: OpaquePointer?,
        samples: [Float],
        language: String?
    ) throws -> String {
        var resolvedLang = language ?? "ru"
        if language == nil, let lid {
            var langBuf = [CChar](repeating: 0, count: 32)
            var prob: Float = 0
            let status = samples.withUnsafeBufferPointer { buf in
                tinylid_detect(lid, buf.baseAddress, buf.count, "ru,en", &langBuf, langBuf.count, &prob)
            }
            if status == 1 {
                let detected = String(cString: langBuf)
                if !detected.isEmpty {
                    resolvedLang = detected
                    log.info("tinylid detected=\(detected, privacy: .public) p=\(prob, format: .fixed(precision: 2))")
                }
            }
        }

        log.info("tinyasr: lang=\(resolvedLang, privacy: .public), samples=\(samples.count)")
        var errBuf = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(models, resolvedLang, 0, &errBuf, errBuf.count) else {
            let reason = String(cString: errBuf)
            throw TranscriberError.tinyASRRecognition(reason.isEmpty ? "не удалось создать сессию" : reason)
        }
        defer { tinyasr_file_free(file) }

        var allWords: [TinyASRWord] = []
        let chunkSize = 16_000
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var offset = 0
            while offset < buf.count {
                let n = min(chunkSize, buf.count - offset)
                tinyasr_file_push(file, base + offset, n)
                while let cStr = tinyasr_file_next(file) {
                    allWords.append(contentsOf: TinyASRWordParser.parseWords(from: String(cString: cStr)))
                }
                offset += n
            }
        }
        tinyasr_file_finish(file)
        while let cStr = tinyasr_file_next(file) {
            allWords.append(contentsOf: TinyASRWordParser.parseWords(from: String(cString: cStr)))
        }

        let text = TinyASRWordParser.joinWords(allWords)
        log.debug("tinyasr output chars=\(text.count), text=\(text, privacy: .private)")
        return text
    }

    /// Resolves a locally available model, preferring the selected one and optionally falling back at startup.
    static func resolveAvailableModel(preferred: WhisperModel, allowFallback: Bool = true) -> WhisperModel? {
        if preferred.isAvailableLocally { return preferred }
        guard allowFallback else { return nil }
        return WhisperModel.allCases.first(where: \.isAvailableLocally)
    }
}

enum TranscriberError: LocalizedError {
    case notLoaded
    case modelMissing(String)
    case modelLoad(String)
    case tinyASRLoad(String)
    case recognition(Int32)
    case tinyASRRecognition(String)

    var errorDescription: String? {
        switch self {
        case .notLoaded: return "Модель не загружена"
        case .modelMissing(let name): return "Модель \(name) не скачана"
        case .modelLoad(let p): return "Не удалось загрузить модель: \(URL(fileURLWithPath: p).lastPathComponent)"
        case .tinyASRLoad(let msg): return "Ошибка загрузки TinyASR: \(msg)"
        case .recognition(let code): return "Ошибка распознавания (код \(code))"
        case .tinyASRRecognition(let msg): return "Ошибка TinyASR: \(msg)"
        }
    }
}
