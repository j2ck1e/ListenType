import Combine
import Foundation

enum RecordingMode: String, CaseIterable, Identifiable {
    case hold
    case toggle

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hold: return "Удержание (Hold-to-talk)"
        case .toggle: return "Переключение (нажать — старт/стоп)"
        }
    }
}

final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard

    @Published var language: String {
        didSet { defaults.set(language, forKey: "language") }
    }
    @Published var hotkeyRightOnly: Bool {
        didSet { defaults.set(hotkeyRightOnly, forKey: "hotkeyRightOnly") }
    }
    @Published var recordingMode: RecordingMode {
        didSet { defaults.set(recordingMode.rawValue, forKey: "recordingMode") }
    }
    @Published var selectedModel: WhisperModel {
        didSet { defaults.set(selectedModel.rawValue, forKey: "selectedModel") }
    }
    @Published var selectedMicUID: String {
        didSet { defaults.set(selectedMicUID, forKey: "selectedMicUID") }
    }
    @Published var postProcessingEnabled: Bool {
        didSet { defaults.set(postProcessingEnabled, forKey: "postProcessingEnabled") }
    }
    @Published var soundFeedbackEnabled: Bool {
        didSet { defaults.set(soundFeedbackEnabled, forKey: "soundFeedbackEnabled") }
    }

    init() {
        language = defaults.string(forKey: "language") ?? "ru"
        hotkeyRightOnly = defaults.object(forKey: "hotkeyRightOnly") as? Bool ?? true
        recordingMode = RecordingMode(rawValue: defaults.string(forKey: "recordingMode") ?? "") ?? .hold
        selectedModel = WhisperModel(rawValue: defaults.string(forKey: "selectedModel") ?? "") ?? .small
        selectedMicUID = defaults.string(forKey: "selectedMicUID") ?? ""
        postProcessingEnabled = defaults.object(forKey: "postProcessingEnabled") as? Bool ?? true
        soundFeedbackEnabled = defaults.object(forKey: "soundFeedbackEnabled") as? Bool ?? false
    }

    var hotkeyDisplayName: String {
        hotkeyRightOnly ? "правый ⌥ Option" : "любой ⌥ Option"
    }

    var shortHotkeyName: String {
        hotkeyRightOnly ? "правый ⌥" : "⌥"
    }
}
