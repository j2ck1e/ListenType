import ServiceManagement
import SwiftUI

/// Wraps SMAppService for launch-at-login.
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval
    }

    static func set(_ enabled: Bool) throws {
        switch (enabled, isEnabled) {
        case (true, false): try SMAppService.mainApp.register()
        case (false, true): try SMAppService.mainApp.unregister()
        default: break
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings = SettingsStore.shared
    @ObservedObject var downloader = ModelDownloader.shared
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginError: String?
    @State private var inputDevices: [AudioInputDevice] = AudioDeviceManager.inputDevices()
    @State private var modelStatusRevision = 0
    @State private var deleteError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox {
                    intro
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Запускать при входе в macOS", isOn: $launchAtLogin)
                            .tint(.green)
                            .onChange(of: launchAtLogin) { newValue in
                                do {
                                    try LaunchAtLogin.set(newValue)
                                    loginError = nil
                                } catch {
                                    launchAtLogin = LaunchAtLogin.isEnabled
                                    loginError = error.localizedDescription
                                }
                            }
                        if let loginError {
                            Text(loginError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        Toggle("Звуковой сигнал начала и конца записи", isOn: $settings.soundFeedbackEnabled)
                            .tint(.green)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Приложение")
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Язык:", selection: $settings.language) {
                            Text("Русский").tag("ru")
                            Text("English").tag("en")
                            Text("Автоопределение").tag("auto")
                        }

                        Picker("Модель:", selection: $settings.selectedModel) {
                            ForEach(WhisperModel.allCases) { model in
                                Text(model.displayName).tag(model)
                            }
                        }

                        modelActionRow

                        downloadedModelsSection

                        if let deleteError {
                            Text(deleteError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        Toggle("Убирать артефакты ([музыка], лишние пробелы)", isOn: $settings.postProcessingEnabled)
                            .tint(.green)

                        Text("Распознавание выполняется полностью локально (Whisper на Metal GPU или Telegram TinyASR на CPU). Интернет нужен только для скачивания модели.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Распознавание речи")
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Picker("Устройство:", selection: $settings.selectedMicUID) {
                                Text("Системный по умолчанию").tag("")
                                ForEach(inputDevices) { device in
                                    Text(device.name).tag(device.uid)
                                }
                            }
                            Button {
                                inputDevices = AudioDeviceManager.inputDevices()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .help("Обновить список микрофонов")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Микрофон")
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Клавиша записи:", selection: $settings.hotkeyRightOnly) {
                            Text("Только правый ⌥ Option (рекомендуется)").tag(true)
                            Text("Любой ⌥ Option").tag(false)
                        }
                        .pickerStyle(.radioGroup)

                        Picker("Режим работы:", selection: $settings.recordingMode) {
                            ForEach(RecordingMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.radioGroup)

                        Text(hotkeyDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Горячая клавиша")
                }

                GroupBox {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "waveform")
                            .foregroundStyle(.orange)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("ListenType")
                                .font(.headline)
                            Text("Диктовка без лишних окон.\nЛокальное распознавание, быстрый результат.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("Разработчик")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Link("JC Design", destination: URL(string: "https://github.com/j2ck1e/ListenType")!)
                                .font(.caption)
                            Text("Версия \(appVersion) · build \(buildNumber)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    EmptyView()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 520, height: 680)
        .onAppear {
            inputDevices = AudioDeviceManager.inputDevices()
            modelStatusRevision += 1
        }
    }

    @ViewBuilder
    private var modelActionRow: some View {
        let _ = modelStatusRevision
        let selected = settings.selectedModel
        if downloader.downloadingModel == selected {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    ProgressView(value: downloader.progress)
                    Text("\(Int(downloader.progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .frame(width: 38, alignment: .trailing)
                    Button("Отмена") {
                        downloader.cancel()
                    }
                }
                if !downloader.statusText.isEmpty {
                    Text(downloader.statusText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        } else if selected.isAvailableLocally {
            HStack {
                Label(
                    selected.formattedDownloadedSize.map { "Модель готова (\($0))" } ?? "Модель готова к работе",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(.green)
                Spacer()
                if selected.isDownloadedInSupport {
                    Button("Удалить", role: .destructive) {
                        deleteModel(selected)
                    }
                    .font(.caption)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Модель не скачана", systemImage: "arrow.down.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Скачать модель") {
                        deleteError = nil
                        downloader.download(selected) { result in
                            modelStatusRevision += 1
                            if case .success = result {
                                Task.detached(priority: .userInitiated) {
                                    try? Transcriber.shared.loadModel(selected)
                                }
                            }
                        }
                    }
                    .disabled(downloader.downloadingModel != nil)
                }
                if let err = downloader.errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    @ViewBuilder
    private var downloadedModelsSection: some View {
        let _ = modelStatusRevision
        let downloaded = WhisperModel.downloadedModels()
        if !downloaded.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Загруженные модели")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(downloaded) { model in
                    HStack(spacing: 8) {
                        Image(systemName: model == settings.selectedModel ? "checkmark.circle.fill" : "internaldrive")
                            .foregroundStyle(model == settings.selectedModel ? .green : .secondary)
                            .font(.caption)
                        Text(model.shortName)
                            .font(.caption)
                        if let size = model.formattedDownloadedSize {
                            Text(size)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            deleteModel(model)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Удалить \(model.shortName)")
                    }
                }
            }
        }
    }

    private func deleteModel(_ model: WhisperModel) {
        do {
            if Transcriber.shared.loadedModel == model {
                Transcriber.shared.unloadModel()
            }
            try downloader.deleteDownloaded(model)
            deleteError = nil
            modelStatusRevision += 1
        } catch {
            deleteError = "Не удалось удалить \(model.shortName): \(error.localizedDescription)"
        }
    }

    private var hotkeyDescription: String {
        switch settings.recordingMode {
        case .hold:
            return "Удерживай \(settings.hotkeyDisplayName) — идёт запись. Отпусти — текст вставится в активное приложение."
        case .toggle:
            return "Нажми \(settings.hotkeyDisplayName) — запись начнётся. Нажми снова — текст распознается и вставится. Esc отменяет запись."
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.and.mic")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Говори. Отпускай. Готово.")
                        .font(.title3.weight(.semibold))
                    Text("Нажми или удерживай ⌥ Option, чтобы начать диктовку")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Text("ListenType распознаёт речь локально и сразу вставляет текст в активное приложение.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.5.1"
    }

    private var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "5"
    }
}
