import AppKit
import os.log

/// Global hotkey monitor supporting both hold-to-talk and toggle modes.
/// kVK_Option = 58 (left), kVK_RightOption = 61 (right) — sides are told apart by event keyCode.
final class HotKeyManager {
    private let log = Logger(subsystem: "ru.jcdesign.listentype.app", category: "hotkey")
    static let leftOptionKey: UInt16 = 58
    static let rightOptionKey: UInt16 = 61
    static let escapeKey: UInt16 = 53

    var onStart: (() -> Void)?
    var onEnd: (() -> Void)?
    var onCancel: (() -> Void)?

    var rightOnly: Bool = true
    var mode: RecordingMode = .hold
    private weak var settingsStore: SettingsStore?

    private(set) var isRecording = false
    private var optionTapArmed = false
    private var localFlagsMonitor: Any?
    private var localKeysMonitor: Any?
    private var globalMonitorFlags: Any?
    private var globalMonitorKeys: Any?

    func start(settings: SettingsStore? = nil) {
        settingsStore = settings
        globalMonitorFlags = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleFlags(keyCode: event.keyCode, flags: event.modifierFlags)
        }
        globalMonitorKeys = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.handleKeyDown(keyCode: event.keyCode)
        }
        // Local monitors cover events inside our own settings window.
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleFlags(keyCode: event.keyCode, flags: event.modifierFlags)
            return event
        }
        localKeysMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.handleKeyDown(keyCode: event.keyCode)
            return event
        }
    }

    func stop() {
        [globalMonitorFlags, globalMonitorKeys, localFlagsMonitor, localKeysMonitor]
            .compactMap { $0 }
            .forEach { NSEvent.removeMonitor($0) }
        globalMonitorFlags = nil
        globalMonitorKeys = nil
        localFlagsMonitor = nil
        localKeysMonitor = nil
        isRecording = false
        optionTapArmed = false
    }

    /// Resets recording state if the pipeline ended externally (e.g., error during toggle mode).
    func resetRecordingState() {
        isRecording = false
        optionTapArmed = false
    }

    func handleFlags(keyCode: UInt16, flags rawFlags: NSEvent.ModifierFlags) {
        if let store = settingsStore {
            rightOnly = store.hotkeyRightOnly
            mode = store.recordingMode
        }

        let flags = rawFlags.intersection(.deviceIndependentFlagsMask)
        let isOptionSide = keyCode == Self.leftOptionKey || keyCode == Self.rightOptionKey
        let sideAllowed = rightOnly ? keyCode == Self.rightOptionKey : isOptionSide

        switch mode {
        case .hold:
            optionTapArmed = false
            if !isRecording && sideAllowed && flags == .option {
                log.info("hotkey DOWN hold (keyCode=\(keyCode))")
                isRecording = true
                onStart?()
            } else if isRecording && flags.isEmpty {
                log.info("hotkey UP hold")
                finish(cancelled: false)
            } else if isRecording && !flags.contains(.option) {
                finish(cancelled: false)
            }

        case .toggle:
            if sideAllowed && flags == .option {
                // Arm toggle on Option key-down; fire on clean key-up so Option+Key shortcuts don't trigger it.
                optionTapArmed = true
            } else if optionTapArmed && flags.isEmpty {
                optionTapArmed = false
                if !isRecording {
                    log.info("hotkey TOGGLE START (keyCode=\(keyCode))")
                    isRecording = true
                    onStart?()
                } else {
                    log.info("hotkey TOGGLE STOP")
                    finish(cancelled: false)
                }
            } else if !flags.isEmpty && flags != .option {
                optionTapArmed = false
            }
        }
    }

    func handleKeyDown(keyCode: UInt16) {
        if let store = settingsStore {
            mode = store.recordingMode
        }

        // Pressing another key while Option is down disarms toggle so Option+key shortcuts pass through.
        optionTapArmed = false

        guard isRecording else { return }
        switch mode {
        case .hold:
            finish(cancelled: true)
        case .toggle:
            if keyCode == Self.escapeKey {
                log.info("hotkey ESC cancel")
                finish(cancelled: true)
            }
        }
    }

    private func finish(cancelled: Bool) {
        isRecording = false
        optionTapArmed = false
        if cancelled { onCancel?() } else { onEnd?() }
    }
}
