import AppKit
import AVFoundation
import Combine
import os.log
import SwiftUI

public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    enum Phase {
        case idle, recording, processing
    }

    private let log = Logger(subsystem: "ru.jcdesign.listentype.app", category: "app")
    private let hotKey = HotKeyManager()
    private let recorder = AudioRecorder()
    private let hud = HUDController()
    private let settings = SettingsStore.shared
    private let history = HistoryStore(limit: 10)

    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var phase: Phase = .idle
    private var recordStartTime: Date?
    private var modelCancellable: AnyCancellable?

    private let hotkeyMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let permissionsMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let historyMenuItem = NSMenuItem(title: "История диктовок", action: nil, keyEquivalent: "")
    private let retryModelMenuItem = NSMenuItem(title: "Загрузить модель повторно", action: #selector(retryModelLoad), keyEquivalent: "")

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupHotKey()
        setupBindings()
        requestMicPermission()

        recorder.onLevel = { [weak self] level in
            self?.hud.updateLevel(level)
        }

        Task.detached(priority: .utility) { [weak self] in
            await self?.loadModelInBackground(allowFallback: true, openSettingsIfMissing: true)
        }

        log.info("launched; accessibility=\(AXIsProcessTrusted())")
        hud.show(.hint(startupHintText()), autoHideAfter: 3)

        if !Paster.canPaste() {
            if let warn = NSImage(systemSymbolName: "mic.badge.plus", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold)) {
                statusItem?.button?.image = warn
                statusItem?.button?.contentTintColor = .systemRed
            }
            hud.show(.error("Нет «Универсального доступа» — диктовка не заработает"), autoHideAfter: 10)
            promptAccessibility()
        }
    }

    // MARK: - Setup

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        applyTrayIcon(phase: .idle)

        let menu = NSMenu()
        menu.addItem(hotkeyMenuItem)
        menu.addItem(.separator())
        menu.addItem(permissionsMenuItem)

        let openPermMenuItem = NSMenuItem(title: "Открыть настройки разрешений…", action: #selector(openPermissions), keyEquivalent: "")
        openPermMenuItem.target = self
        menu.addItem(openPermMenuItem)
        menu.addItem(.separator())

        historyMenuItem.submenu = NSMenu()
        menu.addItem(historyMenuItem)

        retryModelMenuItem.target = self
        retryModelMenuItem.isHidden = true
        menu.addItem(retryModelMenuItem)

        let settingsMenuItem = NSMenuItem(title: "Настройки…", action: #selector(openSettings), keyEquivalent: ",")
        settingsMenuItem.target = self
        menu.addItem(settingsMenuItem)

        menu.addItem(.separator())
        let quitMenuItem = NSMenuItem(title: "Выйти из ListenType", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitMenuItem)
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let ax = AXIsProcessTrusted()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        permissionsMenuItem.title = "Универсальный доступ: \(ax ? "✅" : "❌")   Микрофон: \(mic ? "✅" : "❌")"

        switch settings.recordingMode {
        case .hold:
            hotkeyMenuItem.title = "Удерживай \(settings.hotkeyDisplayName) — диктовка"
        case .toggle:
            hotkeyMenuItem.title = "Нажми \(settings.hotkeyDisplayName) — старт/стоп"
        }

        retryModelMenuItem.isHidden = Transcriber.shared.isLoaded
        rebuildHistoryMenu()
    }

    private func rebuildHistoryMenu() {
        guard let sub = historyMenuItem.submenu else { return }
        sub.removeAllItems()

        if history.entries.isEmpty {
            let empty = NSMenuItem(title: "Пока пусто", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
            return
        }

        for (index, entry) in history.entries.enumerated() {
            let item = NSMenuItem(title: entry.preview, action: #selector(copyHistoryEntry(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            sub.addItem(item)
        }
        sub.addItem(.separator())
        let clear = NSMenuItem(title: "Очистить историю", action: #selector(clearHistory), keyEquivalent: "")
        clear.target = self
        sub.addItem(clear)
    }

    @objc private func copyHistoryEntry(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < history.entries.count else { return }
        let entry = history.entries[sender.tag]
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(entry.text, forType: .string)
        hud.show(.hint("Скопировано в буфер"), autoHideAfter: 1.5)
    }

    @objc private func clearHistory() {
        history.clear()
    }

    @objc private func openPermissions() {
        NSWorkspace.shared.open(URL(string: AXIsProcessTrusted()
            ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            : "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private func setupHotKey() {
        hotKey.onStart = { [weak self] in self?.startRecording() }
        hotKey.onEnd = { [weak self] in self?.stopRecording() }
        hotKey.onCancel = { [weak self] in self?.cancelRecording() }
        hotKey.start(settings: settings)
    }

    private func setupBindings() {
        modelCancellable = settings.$selectedModel
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task.detached(priority: .userInitiated) { [weak self] in
                    await self?.loadModelInBackground(allowFallback: false, openSettingsIfMissing: false)
                }
            }
    }

    private func requestMicPermission() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case .denied, .restricted:
            hud.show(.error("Нет доступа к микрофону (Системные настройки)"), autoHideAfter: 8)
        default:
            break
        }
    }

    private func promptAccessibility() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let alert = NSAlert()
            alert.messageText = "Требуется разрешение"
            alert.informativeText = "ListenType нужно разрешение «Универсальный доступ» для вставки текста. Открой Системные настройки → Конфиденциальность → Универсальный доступ и добавь ListenType."
            alert.addButton(withTitle: "Открыть настройки")
            alert.addButton(withTitle: "Позже")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
        }
    }

    // MARK: - Pipeline

    private func loadModelInBackground(allowFallback: Bool = false, openSettingsIfMissing: Bool = false) async {
        let preferred = await MainActor.run { settings.selectedModel }
        guard let target = Transcriber.resolveAvailableModel(preferred: preferred, allowFallback: allowFallback) else {
            Transcriber.shared.unloadModel()
            await MainActor.run {
                self.updateStatusIcon()
                self.hud.show(.error("Модель не найдена — скачай её в Настройках"), autoHideAfter: 6)
                if openSettingsIfMissing {
                    self.openSettings()
                }
            }
            return
        }

        if target != preferred {
            await MainActor.run { settings.selectedModel = target }
        }

        do {
            try Transcriber.shared.loadModel(target)
            await MainActor.run { self.updateStatusIcon() }
        } catch {
            log.error("model load failed: \(error.localizedDescription, privacy: .public)")
            await MainActor.run {
                self.hud.show(.error(error.localizedDescription), autoHideAfter: 8)
            }
        }
    }

    @objc private func retryModelLoad() {
        hud.show(.processing)
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let preferred = await MainActor.run { self.settings.selectedModel }
            do {
                try Transcriber.shared.loadModel(preferred)
                await MainActor.run { self.hud.show(.done, autoHideAfter: 1.5) }
            } catch {
                await MainActor.run { self.hud.show(.error(error.localizedDescription), autoHideAfter: 5) }
            }
        }
    }

    private func startRecording() {
        log.info("startRecording, phase=\(String(describing: self.phase), privacy: .public), ax=\(AXIsProcessTrusted()), modelLoaded=\(Transcriber.shared.isLoaded)")
        guard phase == .idle else {
            hotKey.resetRecordingState()
            return
        }
        guard Paster.canPaste() else {
            hotKey.resetRecordingState()
            hud.show(.error("Нужно разрешение «Универсальный доступ»"), autoHideAfter: 4)
            return
        }
        guard Transcriber.shared.isLoaded else {
            hotKey.resetRecordingState()
            if !settings.selectedModel.isAvailableLocally {
                hud.show(.error("Скачай выбранную модель в Настройках"), autoHideAfter: 4)
                openSettings()
            } else {
                hud.show(.error("Модель ещё загружается…"), autoHideAfter: 3)
                Task.detached(priority: .userInitiated) { [weak self] in
                    await self?.loadModelInBackground(allowFallback: false, openSettingsIfMissing: false)
                }
            }
            return
        }

        do {
            try recorder.start(deviceUID: settings.selectedMicUID)
            recordStartTime = Date()
            phase = .recording
            if settings.soundFeedbackEnabled {
                NSSound(named: "Tink")?.play()
            }
            hud.show(.recording(hint: recordingHintText()))
            updateStatusIcon()
        } catch {
            hotKey.resetRecordingState()
            log.error("recorder.start failed: \(error.localizedDescription, privacy: .public)")
            hud.show(.error("Микрофон недоступен"), autoHideAfter: 4)
        }
    }

    private func stopRecording() {
        guard phase == .recording else { return }
        phase = .processing
        if settings.soundFeedbackEnabled {
            NSSound(named: "Pop")?.play()
        }
        hud.show(.processing)
        updateStatusIcon()

        let samples = recorder.stop()
        let held = recordStartTime.map { Date().timeIntervalSince($0) } ?? 0
        log.info("stopped, held=\(held, format: .fixed(precision: 2))s samples=\(samples.count) (\(String(format: "%.1f", Double(samples.count)/16000.0))s audio)")
        let skip = held < 0.35 || samples.count < 3200

        let language = settings.language
        let postProcess = settings.postProcessingEnabled

        Task.detached(priority: .userInitiated) { [weak self] in
            await self?.process(samples: samples, skip: skip, language: language, postProcess: postProcess)
        }
    }

    private func cancelRecording() {
        guard phase == .recording else { return }
        _ = recorder.stop()
        phase = .idle
        hud.hide()
        updateStatusIcon()
    }

    private func process(samples: [Float], skip: Bool, language: String, postProcess: Bool) async {
        defer {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.phase = .idle
                self.updateStatusIcon()
            }
        }

        guard !skip else {
            log.info("skipped (too short)")
            await MainActor.run {
                let msg = self.settings.recordingMode == .hold
                    ? "Слишком коротко — зажми \(self.settings.shortHotkeyName) и говори подольше"
                    : "Слишком коротко — речь не распознана"
                self.hud.show(.hint(msg), autoHideAfter: 2)
            }
            return
        }

        do {
            let t0 = Date()
            var text = try await Transcriber.shared.transcribe(samples: samples, language: language)
            log.info("transcribed in \(Date().timeIntervalSince(t0), format: .fixed(precision: 1))s, chars=\(text.count)")

            if postProcess {
                text = TextPostProcessor.clean(text)
            }

            guard !text.isEmpty else {
                await MainActor.run { self.hud.show(.hint("Речь не распознана"), autoHideAfter: 2) }
                return
            }

            let finalText = text
            await MainActor.run {
                self.history.add(finalText)
                Paster.paste(finalText)
                self.log.info("pasted, chars=\(finalText.count)")
                self.hud.show(.done, autoHideAfter: 1)
            }
        } catch {
            log.error("pipeline error: \(error.localizedDescription, privacy: .public)")
            await MainActor.run {
                self.hud.show(.error(error.localizedDescription), autoHideAfter: 4)
            }
        }
    }

    private func startupHintText() -> String {
        switch settings.recordingMode {
        case .hold: return "ListenType: удерживай \(settings.shortHotkeyName) и говори"
        case .toggle: return "ListenType: нажми \(settings.shortHotkeyName) для записи"
        }
    }

    private func recordingHintText() -> String {
        switch settings.recordingMode {
        case .hold: return "\(settings.shortHotkeyName) отпустить"
        case .toggle: return "\(settings.shortHotkeyName) стоп · Esc отмена"
        }
    }

    private func updateStatusIcon() {
        applyTrayIcon(phase: phase)
    }

    /// Menu bar icon: monochrome outline mic+waveform template (adapts to menu bar theme),
    /// tinted red/orange during recording/processing.
    private func applyTrayIcon(phase: Phase) {
        guard let button = statusItem?.button else { return }
        let symbolName = "waveform.and.mic"
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ListenType")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold)) else { return }

        switch phase {
        case .idle:
            image.isTemplate = true
            button.contentTintColor = nil
        case .recording:
            image.isTemplate = false
            button.contentTintColor = .systemRed
        case .processing:
            image.isTemplate = false
            button.contentTintColor = .systemOrange
        }
        button.image = image
        button.title = ""
    }

    // MARK: - Actions

    @objc private func openSettings() {
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ListenType — Настройки"
        window.contentView = NSHostingView(rootView: SettingsView())
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
    }
}
