import Foundation
import os.lock
import WhisperC

/// Local speech-to-text via whisper.cpp. Model is loaded once and reused.
final class Transcriber {
    static let shared = Transcriber()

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
        }
    }

    var isLoaded: Bool {
        lock.withLock { $0.context != nil }
    }

    func transcribe(samples: [Float], language: String?) async throws -> String {
        let languageCopy = (language?.isEmpty == false && language != "auto") ? language : nil
        return try await Task.detached(priority: .userInitiated) {
            try self.transcribeSync(samples: samples, language: languageCopy)
        }.value
    }

    private func transcribeSync(samples: [Float], language: String?) throws -> String {
        trace("whisper: lang=\(language ?? "auto"), \(samples.count) samples")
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
            trace("whisper raw: \(text.prefix(120))")
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func defaultModelURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ListenType/ggml-small.bin", isDirectory: false)
        if FileManager.default.fileExists(atPath: support.path) { return support }
        // Distribution builds ship the model inside the app bundle.
        if let bundled = Bundle.main.url(forResource: "ggml-small", withExtension: "bin") { return bundled }
        return support
    }
}

enum TranscriberError: LocalizedError {
    case notLoaded
    case modelLoad(String)
    case recognition(Int32)

    var errorDescription: String? {
        switch self {
        case .notLoaded: return "Модель whisper не загружена"
        case .modelLoad(let p): return "Не удалось загрузить модель: \(p)"
        case .recognition(let code): return "Ошибка распознавания (код \(code))"
        }
    }
}
