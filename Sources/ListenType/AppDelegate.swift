import AppKit
import SwiftUI
import AVFoundation
import os.log

let log = Logger(subsystem: "ru.jcdesign.listentype.app", category: "app")

@inline(__always)
func trace(_ msg: String) {
    let path = "/tmp/listentype.log"
    if !FileManager.default.fileExists(atPath: path) {
        FileManager.default.createFile(atPath: path, contents: nil)
    }
    let line = "[\(Date().timeIntervalSince1970)] \(msg)\n"
    if let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile()
        fh.write(Data(line.utf8))
        fh.closeFile()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    enum Phase {
        case idle, recording, processing
    }

    private let hotKey = HotKeyManager()
    private let recorder = AudioRecorder()
    private let hud = HUDController()
    private let settings = SettingsStore.shared
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var phase: Phase = .idle
    private var recordStartTime: Date?
    private let permissionsMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupEditMenu()
        setupStatusItem()
        setupHotKey()
        requestMicPermission()
        Task.detached(priority: .utility) {
            self.loadModelIfNeeded()
        }
        log.info("launched; accessibility=\(AXIsProcessTrusted())")
        hud.show(.hint("ListenType: удерживай правый ⌥ и говори"), autoHideAfter: 3)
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

    /// Without a main Edit menu, ⌘C/⌘V/⌘Z never reach text fields in an accessory app.
    private func setupEditMenu() {
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Правка")
        editMenu.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "Повторить", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Копировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Выделить всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        applyTrayIcon(phase: .idle)
        let menu = NSMenu()
        menu.addItem(withTitle: "Удерживай правый ⌥ Option — диктовка", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(permissionsMenuItem)
        let openPermMenuItem = NSMenuItem(title: "Открыть настройки разрешений…", action: #selector(openPermissions), keyEquivalent: "")
        openPermMenuItem.target = self
        menu.addItem(openPermMenuItem)
        menu.addItem(.separator())

        let settingsMenuItem = NSMenuItem(title: "Настройки…", action: #selector(openSettings), keyEquivalent: ",")
        settingsMenuItem.target = self
        menu.addItem(settingsMenuItem)

        let modelMenuItem = NSMenuItem(title: "Перезагрузить модель", action: #selector(reloadModel), keyEquivalent: "")
        modelMenuItem.target = self
        menu.addItem(modelMenuItem)

        let testMenuItem = NSMenuItem(title: "Тест записи (5 сек, не трогай ⌥)", action: #selector(testRecording), keyEquivalent: "")
        testMenuItem.target = self
        menu.addItem(testMenuItem)

        menu.addItem(.separator())
        let quitMenuItem = NSMenuItem(title: "Выйти из ListenType", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitMenuItem)
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let ax = AXIsProcessTrusted()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        permissionsMenuItem.title = "Универсальный доступ: \(ax ? "✅" : "❌")   Микрофон: \(mic ? "✅" : "❌")"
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

    private func loadModelIfNeeded() {
        do {
            try Transcriber.shared.loadModel(path: Transcriber.defaultModelURL().path)
            DispatchQueue.main.async { self.updateStatusIcon() }
        } catch {
            DispatchQueue.main.async {
                self.hud.show(.error("Модель не загружена: запусти Scripts/download-model.sh"), autoHideAfter: 10)
            }
        }
    }

    @objc private func reloadModel() {
        hud.show(.processing)
        Task.detached(priority: .userInitiated) {
            do {
                try Transcriber.shared.loadModel(path: Transcriber.defaultModelURL().path)
                await MainActor.run { self.hud.show(.done, autoHideAfter: 1.5) }
            } catch {
                await MainActor.run { self.hud.show(.error("\(error.localizedDescription)"), autoHideAfter: 5) }
            }
        }
    }

    /// Full pipeline test without the hotkey: records 5s, transcribes, cleans, pastes.
    @objc private func testRecording() {
        trace("TEST: begin")
        hud.show(.recording)
        phase = .processing
        updateStatusIcon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [self] in
            do {
                try recorder.start()
                trace("TEST: engine started")
            } catch {
                trace("TEST: engine failed: \(error)")
                hud.show(.error("Микрофон недоступен"), autoHideAfter: 4)
                phase = .idle
                return
            }
            // engine needs a moment to deliver first buffers
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + 3.5) { [self] in
                let samples = recorder.stop()
                trace("TEST: stopped, samples=\(samples.count)")
                phase = .idle
                updateStatusIcon()
                guard samples.count >= 3200 else {
                    hud.show(.hint("Микрофон не записал звук (\(samples.count) сэмплов). Проверь устройство ввода."), autoHideAfter: 6)
                    return
                }
                hud.show(.processing)
                Task.detached { await self.process(samples: samples, skip: false) }
            }
        }
    }

    private func startRecording() {
        trace("startRecording enter")
        log.info("startRecording, phase=\(String(describing: self.phase)), ax=\(AXIsProcessTrusted()), modelLoaded=\(Transcriber.shared.isLoaded)")
        guard phase == .idle else { trace("guard phase failed"); return }
        guard Paster.canPaste() else {
            trace("guard AX failed")
            hud.show(.error("Нужно разрешение «Универсальный доступ»"), autoHideAfter: 4)
            return
        }
        guard Transcriber.shared.isLoaded else {
            trace("guard model failed")
            hud.show(.error("Модель ещё загружается…"), autoHideAfter: 3)
            loadModelIfNeeded()
            return
        }
        trace("all guards passed, starting engine")
        do {
            try recorder.start()
            trace("recorder started ok")
            recordStartTime = Date()
            phase = .recording
            hud.show(.recording)
            updateStatusIcon()
        } catch {
            trace("recorder.start threw: \(error)")
            log.error("recorder.start failed: \(error.localizedDescription)")
            hud.show(.error("Микрофон недоступен"), autoHideAfter: 4)
        }
    }

    private func stopRecording() {
        trace("stopRecording enter")
        guard phase == .recording else { trace("stopRecording guard failed"); return }
        phase = .processing
        hud.show(.processing)
        updateStatusIcon()

        let samples = recorder.stop()
        let held = recordStartTime.map { Date().timeIntervalSince($0) } ?? 0
        trace("stopped: held=\(held)s samples=\(samples.count)")
        log.info("stopped, held=\(held, format: .fixed(precision: 2))s samples=\(samples.count) (\(String(format: "%.1f", Double(samples.count)/16000.0))s audio)")
        let skip = held < 0.35 || samples.count < 3200

        Task.detached(priority: .userInitiated) { [weak self] in
            await self?.process(samples: samples, skip: skip)
        }
    }

    private func cancelRecording() {
        guard phase == .recording else { return }
        _ = recorder.stop()
        phase = .idle
        hud.hide()
        updateStatusIcon()
    }

    private func process(samples: [Float], skip: Bool) async {
        defer {
            DispatchQueue.main.async {
                self.phase = .idle
                self.updateStatusIcon()
            }
        }
        guard !skip else {
            log.info("skipped (too short)")
            await MainActor.run { self.hud.show(.hint("Слишком коротко — зажми ⌥ и говори подольше"), autoHideAfter: 2) }
            return
        }

        do {
            trace("transcribe begin (\(samples.count) samples)")
            let t0 = Date()
            var text = try await Transcriber.shared.transcribe(samples: samples, language: settings.language)
            trace("transcribe done, chars=\(text.count), took \(Date().timeIntervalSince(t0))s")
            log.info("transcribed in \(Date().timeIntervalSince(t0), format: .fixed(precision: 1))s, chars=\(text.count)")
            guard !text.isEmpty else {
                await MainActor.run { self.hud.show(.hint("Речь не распознана"), autoHideAfter: 2) }
                return
            }

            trace("cleanup: enabled=\(settings.cleanupEnabled) hasKey=\(settings.hasAPIKey)")
            if settings.cleanupEnabled && settings.hasAPIKey,
               let serverURL = URL(string: settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
               serverURL.scheme == "http" || serverURL.scheme == "https" {
                let cleaner = TextCleaner(
                    apiKey: settings.apiKey,
                    baseURL: serverURL,
                    model: settings.model
                )
                do {
                    let cleaned = try await cleaner.clean(text)
                    log.info("cleaned, chars=\(cleaned.count)")
                    trace("cleanup ok, raw=\(text.count)ch cleaned=\(cleaned.count)ch")
                    if !cleaned.isEmpty { text = cleaned }
                } catch {
                    // Fall back to raw transcript on API failure.
                    log.warning("cleanup failed: \(error.localizedDescription)")
                    trace("cleanup FAILED: \(error.localizedDescription)")
                    await MainActor.run {
                        self.hud.show(.error("ИИ-очистка недоступна, вставлен сырой текст"), autoHideAfter: 3)
                    }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }

            let final = text
            await MainActor.run {
                Paster.paste(final)
                trace("pasted, chars=\(final.count)")
                log.info("pasted, chars=\(final.count)")
                self.hud.show(.done, autoHideAfter: 1)
            }
        } catch {
            log.error("pipeline error: \(error.localizedDescription)")
            await MainActor.run {
                self.hud.show(.error(error.localizedDescription), autoHideAfter: 4)
            }
        }
    }

    private func updateStatusIcon() {
        applyTrayIcon(phase: phase)
    }

    /// Menu bar icon: monochrome outline mic template (adapts to menu bar theme),
    /// tinted red/orange during recording/processing.
    private func applyTrayIcon(phase: Phase) {
        guard let button = statusItem?.button else { return }
        let symbolName = phase == .processing ? "waveform" : "mic"
        guard var image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ListenType")?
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
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 700),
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
