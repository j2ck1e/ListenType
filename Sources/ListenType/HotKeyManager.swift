import AppKit
import os.log

/// Global hold-to-talk hotkey: press and hold Option (⌥) to record, release to transcribe.
/// kVK_Option = 58 (left), kVK_RightOption = 61 (right) — sides are told apart by event keyCode.
final class HotKeyManager {
    private let log = Logger(subsystem: "ru.jcdesign.listentype.app", category: "hotkey")
    private static let leftOptionKey: UInt16 = 58
    private static let rightOptionKey: UInt16 = 61

    var onStart: (() -> Void)?
    var onEnd: (() -> Void)?
    var onCancel: (() -> Void)?
    /// When true, only the RIGHT Option key triggers recording.
    var rightOnly: Bool = true
    private weak var settingsStore: SettingsStore?

    private(set) var isRecording = false
    private var localMonitor: Any?
    private var globalMonitorFlags: Any?
    private var globalMonitorKeys: Any?

    func start(settings: SettingsStore? = nil) {
        settingsStore = settings
        globalMonitorFlags = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleFlags(event)
        }
        globalMonitorKeys = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] _ in
            guard let self, self.isRecording else { return }
            self.finish(cancelled: true)
        }
        // Local monitor covers events inside our own settings window.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleFlags(event)
            return event
        }
    }

    func stop() {
        [globalMonitorFlags, globalMonitorKeys, localMonitor].compactMap { $0 }.forEach { NSEvent.removeMonitor($0) }
        globalMonitorFlags = nil
        globalMonitorKeys = nil
        localMonitor = nil
        isRecording = false
    }

    private func handleFlags(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if let store = settingsStore { rightOnly = store.hotkeyRightOnly }
        let isOptionSide = event.keyCode == Self.leftOptionKey || event.keyCode == Self.rightOptionKey
        let sideAllowed = rightOnly ? event.keyCode == Self.rightOptionKey : isOptionSide

        if !isRecording && sideAllowed && flags == .option {
            log.info("hotkey DOWN (keyCode=\(event.keyCode))")
            isRecording = true
            onStart?()
        } else if isRecording && flags.isEmpty {
            log.info("hotkey UP")
            finish(cancelled: false)
        }
    }

    private func finish(cancelled: Bool) {
        isRecording = false
        if cancelled { onCancel?() } else { onEnd?() }
    }
}
