import Combine
import Foundation

enum SpeechEngine {
    case whisper
    case tinyASR
}

struct ModelDownloadSpec {
    let url: URL
    let destinationURL: URL
    let isGzipped: Bool
    let expectedBytes: Int64
}

enum WhisperModel: String, CaseIterable, Identifiable {
    case tinyASR = "tinyasr"
    case tiny
    case base
    case small
    case medium
    case largeV3TurboQ5 = "large-v3-turbo-q5_0"

    var id: String { rawValue }

    var engine: SpeechEngine {
        self == .tinyASR ? .tinyASR : .whisper
    }

    var fileName: String {
        switch self {
        case .tinyASR: return "en-ru-uk.tzf"
        default: return "ggml-\(rawValue).bin"
        }
    }

    var resourceName: String { "ggml-\(rawValue)" }

    var shortName: String {
        switch self {
        case .tinyASR: return "TinyASR (Telegram)"
        case .tiny: return "Whisper Tiny"
        case .base: return "Whisper Base"
        case .small: return "Whisper Small"
        case .medium: return "Whisper Medium"
        case .largeV3TurboQ5: return "Whisper Large v3 Turbo Q5"
        }
    }

    var displayName: String {
        switch self {
        case .tinyASR: return "TinyASR Telegram (~39 МБ · ru/en · быстрая)"
        case .tiny: return "Whisper Tiny (~75 МБ · максимальная скорость)"
        case .base: return "Whisper Base (~142 МБ · быстрая)"
        case .small: return "Whisper Small (~466 МБ · баланс)"
        case .medium: return "Whisper Medium (~1.5 ГБ · высокое качество)"
        case .largeV3TurboQ5: return "Whisper Large v3 Turbo Q5 (~574 МБ · лучшее качество)"
        }
    }

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ListenType", isDirectory: true)
    }

    static var tinyASRDirectory: URL {
        supportDirectory.appendingPathComponent("tinyasr", isDirectory: true)
    }

    static var tinyASRModelURL: URL {
        tinyASRDirectory.appendingPathComponent("en-ru-uk.tzf", isDirectory: false)
    }

    static var tinyASRVADURL: URL {
        tinyASRDirectory.appendingPathComponent("silero_vad.onnx", isDirectory: false)
    }

    static var tinyASRLIDURL: URL {
        tinyASRDirectory.appendingPathComponent("tinylid.bin", isDirectory: false)
    }

    var supportURL: URL {
        switch self {
        case .tinyASR: return Self.tinyASRDirectory
        default: return Self.supportDirectory.appendingPathComponent(fileName, isDirectory: false)
        }
    }

    var bundledURL: URL? {
        guard engine == .whisper else { return nil }
        return Bundle.main.url(forResource: resourceName, withExtension: "bin")
    }

    var downloadSpecs: [ModelDownloadSpec] {
        switch self {
        case .tinyASR:
            let base = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models"
            return [
                ModelDownloadSpec(
                    url: URL(string: "\(base)/en-ru-uk.tzf.gz")!,
                    destinationURL: Self.tinyASRModelURL,
                    isGzipped: true,
                    expectedBytes: 33_400_935
                ),
                ModelDownloadSpec(
                    url: URL(string: "\(base)/silero_vad.onnx.gz")!,
                    destinationURL: Self.tinyASRVADURL,
                    isGzipped: true,
                    expectedBytes: 1_936_861
                ),
                ModelDownloadSpec(
                    url: URL(string: "\(base)/tinylid.bin.gz")!,
                    destinationURL: Self.tinyASRLIDURL,
                    isGzipped: true,
                    expectedBytes: 3_877_996
                ),
            ]
        default:
            return [
                ModelDownloadSpec(
                    url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")!,
                    destinationURL: supportURL,
                    isGzipped: false,
                    expectedBytes: estimatedBytes
                ),
            ]
        }
    }

    private var estimatedBytes: Int64 {
        switch self {
        case .tinyASR: return 39_215_792
        case .tiny: return 77_691_713
        case .base: return 147_951_465
        case .small: return 487_601_967
        case .medium: return 1_533_763_059
        case .largeV3TurboQ5: return 574_041_195
        }
    }

    /// Returns the existing local URL (Application Support first, then app bundle), or nil if not downloaded.
    var resolvedURL: URL? {
        switch self {
        case .tinyASR:
            let fm = FileManager.default
            if fm.fileExists(atPath: Self.tinyASRModelURL.path),
               fm.fileExists(atPath: Self.tinyASRVADURL.path) {
                return Self.tinyASRDirectory
            }
            return nil
        default:
            if FileManager.default.fileExists(atPath: supportURL.path) {
                return supportURL
            }
            return bundledURL
        }
    }

    var isAvailableLocally: Bool { resolvedURL != nil }

    var isDownloadedInSupport: Bool {
        let fm = FileManager.default
        switch self {
        case .tinyASR:
            return fm.fileExists(atPath: Self.tinyASRModelURL.path)
                && fm.fileExists(atPath: Self.tinyASRVADURL.path)
        default:
            return fm.fileExists(atPath: supportURL.path)
        }
    }

    /// Disk footprint in bytes of files stored in Application Support for this model.
    var downloadedSizeBytes: Int64? {
        let fm = FileManager.default
        switch self {
        case .tinyASR:
            guard fm.fileExists(atPath: Self.tinyASRDirectory.path) else { return nil }
            let files = [Self.tinyASRModelURL, Self.tinyASRVADURL, Self.tinyASRLIDURL]
            var total: Int64 = 0
            for url in files {
                if let attrs = try? fm.attributesOfItem(atPath: url.path),
                   let size = attrs[.size] as? NSNumber {
                    total += size.int64Value
                }
            }
            return total > 0 ? total : nil
        default:
            guard let attrs = try? fm.attributesOfItem(atPath: supportURL.path),
                  let size = attrs[.size] as? NSNumber
            else { return nil }
            return size.int64Value
        }
    }

    var formattedDownloadedSize: String? {
        guard let bytes = downloadedSizeBytes else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func downloadedModels() -> [WhisperModel] {
        allCases.filter(\.isDownloadedInSupport)
    }
}

/// Downloads and unpacks local Whisper and TinyASR models with combined progress reporting.
final class ModelDownloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = ModelDownloader()

    @Published private(set) var downloadingModel: WhisperModel?
    @Published private(set) var progress: Double = 0
    @Published private(set) var statusText: String = ""
    @Published private(set) var errorMessage: String?

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var specs: [ModelDownloadSpec] = []
    private var currentIndex = 0
    private var completedBytes: Int64 = 0
    private var totalExpectedBytes: Int64 = 1
    private var completionHandler: ((Result<URL, Error>) -> Void)?

    func download(_ model: WhisperModel, completion: @escaping (Result<URL, Error>) -> Void) {
        cancel()
        errorMessage = nil
        progress = 0
        statusText = "Подготовка…"
        downloadingModel = model
        specs = model.downloadSpecs
        currentIndex = 0
        completedBytes = 0
        totalExpectedBytes = max(1, specs.reduce(0) { $0 + $1.expectedBytes })
        completionHandler = completion

        let config = URLSessionConfiguration.default
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        self.session = session
        startNextFile()
    }

    func cancel() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        downloadingModel = nil
        specs = []
        currentIndex = 0
        completedBytes = 0
        progress = 0
        statusText = ""
        completionHandler = nil
    }

    func deleteDownloaded(_ model: WhisperModel) throws {
        if downloadingModel == model {
            cancel()
        }
        let fm = FileManager.default
        switch model {
        case .tinyASR:
            if fm.fileExists(atPath: WhisperModel.tinyASRDirectory.path) {
                try fm.removeItem(at: WhisperModel.tinyASRDirectory)
            }
        default:
            if fm.fileExists(atPath: model.supportURL.path) {
                try fm.removeItem(at: model.supportURL)
            }
        }
    }

    private func startNextFile() {
        guard let session, currentIndex < specs.count else {
            if let model = downloadingModel {
                finish(with: .success(model.supportURL))
            }
            return
        }
        let spec = specs[currentIndex]
        if specs.count > 1 {
            statusText = "Файл \(currentIndex + 1) из \(specs.count)…"
        } else {
            statusText = "Скачивание…"
        }
        let task = session.downloadTask(with: spec.url)
        self.task = task
        task.resume()
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard currentIndex < specs.count else { return }
        let fileExpected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : specs[currentIndex].expectedBytes
        let remainingExpected = specs[(currentIndex + 1)...].reduce(Int64(0)) { $0 + $1.expectedBytes }
        let denominator = max(1, completedBytes + fileExpected + remainingExpected)
        let currentProgress = Double(completedBytes + totalBytesWritten) / Double(denominator)
        progress = min(0.99, max(0, currentProgress))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard currentIndex < specs.count else { return }
        let spec = specs[currentIndex]

        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let err = NSError(
                domain: "ModelDownloader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Ошибка загрузки (HTTP \(http.statusCode))"]
            )
            finish(with: .failure(err))
            return
        }

        // Move the downloaded file out of URLSession's ephemeral location before returning from the delegate callback.
        let stagedTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("listentype-dl-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: stagedTemp)
        } catch {
            finish(with: .failure(error))
            return
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: stagedTemp.path)[.size] as? NSNumber)?.int64Value ?? spec.expectedBytes

        if spec.isGzipped {
            statusText = "Распаковка \(spec.destinationURL.lastPathComponent)…"
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let fm = FileManager.default
                let parent = spec.destinationURL.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)

                let finalTemp = parent.appendingPathComponent(".\(spec.destinationURL.lastPathComponent).part-\(UUID().uuidString)")
                defer {
                    try? fm.removeItem(at: stagedTemp)
                    try? fm.removeItem(at: finalTemp)
                }

                if spec.isGzipped {
                    try GzipDecompressor.decompress(source: stagedTemp, destination: finalTemp)
                } else {
                    try fm.moveItem(at: stagedTemp, to: finalTemp)
                }

                if fm.fileExists(atPath: spec.destinationURL.path) {
                    try fm.removeItem(at: spec.destinationURL)
                }
                try fm.moveItem(at: finalTemp, to: spec.destinationURL)

                DispatchQueue.main.async {
                    guard let self, self.downloadingModel != nil else { return }
                    self.completedBytes += fileSize
                    self.currentIndex += 1
                    if self.currentIndex >= self.specs.count {
                        self.progress = 1.0
                        if let model = self.downloadingModel {
                            self.finish(with: .success(model.supportURL))
                        }
                    } else {
                        self.startNextFile()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.finish(with: .failure(error))
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error as NSError?, error.code != NSURLErrorCancelled {
            finish(with: .failure(error))
        }
    }

    private func finish(with result: Result<URL, Error>) {
        let handler = completionHandler
        completionHandler = nil
        downloadingModel = nil
        specs = []
        currentIndex = 0
        completedBytes = 0
        progress = 0
        statusText = ""
        task = nil
        session?.finishTasksAndInvalidate()
        session = nil

        if case .failure(let error) = result {
            errorMessage = error.localizedDescription
        }
        handler?(result)
    }
}
