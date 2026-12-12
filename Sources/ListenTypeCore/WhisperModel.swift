import Combine
import Foundation

enum WhisperModel: String, CaseIterable, Identifiable {
    case tiny
    case base
    case small
    case medium
    case largeV3TurboQ5 = "large-v3-turbo-q5_0"

    var id: String { rawValue }

    var fileName: String { "ggml-\(rawValue).bin" }

    var resourceName: String { "ggml-\(rawValue)" }

    var displayName: String {
        switch self {
        case .tiny: return "Tiny (~75 МБ · максимальная скорость)"
        case .base: return "Base (~142 МБ · быстрая)"
        case .small: return "Small (~466 МБ · баланс)"
        case .medium: return "Medium (~1.5 ГБ · высокое качество)"
        case .largeV3TurboQ5: return "Large v3 Turbo Q5 (~574 МБ · лучшее качество)"
        }
    }

    var downloadURL: URL {
        URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")!
    }

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ListenType", isDirectory: true)
    }

    var supportURL: URL {
        Self.supportDirectory.appendingPathComponent(fileName, isDirectory: false)
    }

    var bundledURL: URL? {
        Bundle.main.url(forResource: resourceName, withExtension: "bin")
    }

    /// Returns the existing local URL (Application Support first, then app bundle), or nil if not downloaded.
    var resolvedURL: URL? {
        if FileManager.default.fileExists(atPath: supportURL.path) {
            return supportURL
        }
        return bundledURL
    }

    var isAvailableLocally: Bool { resolvedURL != nil }

    var isDownloadedInSupport: Bool {
        FileManager.default.fileExists(atPath: supportURL.path)
    }
}

/// Downloads local ggml Whisper models with progress reporting.
final class ModelDownloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = ModelDownloader()

    @Published private(set) var downloadingModel: WhisperModel?
    @Published private(set) var progress: Double = 0
    @Published private(set) var errorMessage: String?

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var completionHandler: ((Result<URL, Error>) -> Void)?

    func download(_ model: WhisperModel, completion: @escaping (Result<URL, Error>) -> Void) {
        cancel()
        errorMessage = nil
        progress = 0
        downloadingModel = model
        completionHandler = completion

        let config = URLSessionConfiguration.default
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        self.session = session
        let task = session.downloadTask(with: model.downloadURL)
        self.task = task
        task.resume()
    }

    func cancel() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        downloadingModel = nil
        progress = 0
        completionHandler = nil
    }

    func deleteDownloaded(_ model: WhisperModel) throws {
        if FileManager.default.fileExists(atPath: model.supportURL.path) {
            try FileManager.default.removeItem(at: model.supportURL)
        }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let model = downloadingModel else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let err = NSError(
                domain: "ModelDownloader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Ошибка загрузки (HTTP \(http.statusCode))"]
            )
            finish(with: .failure(err))
            return
        }

        do {
            try FileManager.default.createDirectory(
                at: WhisperModel.supportDirectory,
                withIntermediateDirectories: true
            )
            let target = model.supportURL
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.moveItem(at: location, to: target)
            finish(with: .success(target))
        } catch {
            finish(with: .failure(error))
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
        progress = 0
        task = nil
        session?.finishTasksAndInvalidate()
        session = nil

        if case .failure(let error) = result {
            errorMessage = error.localizedDescription
        }
        handler?(result)
    }
}
