import Foundation
import os.lock
import os.log
import WhisperC

/// Local speech-to-text via whisper.cpp. Model is loaded once and reused.
final class Transcriber {
    static let shared = Transcriber()

    private let log = Logger(subsystem: "ru.jcdesign.listentype.app", category: "transcriber")

    private struct State {
        var context: OpaquePointer?
        var modelPath: String = ""
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    /// Loads (or switches) the ggml model. Blocks; call from background.
    func loadModel(path: String) throws {
        try lock.withLock { state in
            if state.context != nil, path == state.modelPath { return }
            if let ctx = state.context {
                whisper_free(ctx)
                state.context = nil
            }
            var params = whisper_context_default_params()
            params.use_gpu = true
            params.flash_attn = true
            guard let ctx = whisper_init_from_file_with_params(path, params) else {
                throw TranscriberError.modelLoad(path)
            }
            state.context = ctx
            state.modelPath = path
            log.info("Loaded model: \(URL(fileURLWithPath: path).lastPathComponent, privacy: .public)")
        }
    }

    var isLoaded: Bool {
        lock.withLock { $0.context != nil }
    }

    var loadedModelPath: String {
        lock.withLock { $0.modelPath }
    }

    func transcribe(samples: [Float], language: String?) async throws -> String {
        let languageCopy = (language?.isEmpty == false && language != "auto") ? language : nil
        return try await Task.detached(priority: .userInitiated) {
            try self.transcribeSync(samples: samples, language: languageCopy)
        }.value
    }

    private func transcribeSync(samples: [Float], language: String?) throws -> String {
        log.info("whisper: lang=\(language ?? "auto", privacy: .public), samples=\(samples.count)")
        return try lock.withLock { state in
            guard let ctx = state.context else { throw TranscriberError.notLoaded }
            var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
            params.n_threads = Int32(max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
            params.print_progress = false
            params.print_special = false
            params.print_realtime = false
            params.print_timestamps = false
            params.no_context = true
            params.single_segment = false

            var langPtr: UnsafeMutablePointer<CChar>?
            defer { free(langPtr) } // must outlive whisper_full
            if let language {
                langPtr = strdup(language)
                params.language = UnsafePointer(langPtr)
            } else {
                params.language = nil // auto-detect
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
    }

    /// Resolves URL for the selected model, falling back to any locally available model if needed.
    static func resolveModelURL(preferred: WhisperModel) -> URL {
        if let url = preferred.resolvedURL { return url }
        for fallback in WhisperModel.allCases {
            if let url = fallback.resolvedURL { return url }
        }
        return preferred.supportURL
    }
}

enum TranscriberError: LocalizedError {
    case notLoaded
    case modelLoad(String)
    case recognition(Int32)

    var errorDescription: String? {
        switch self {
        case .notLoaded: return "Модель whisper не загружена"
        case .modelLoad(let p): return "Не удалось загрузить модель: \(URL(fileURLWithPath: p).lastPathComponent)"
        case .recognition(let code): return "Ошибка распознавания (код \(code))"
        }
    }
}
