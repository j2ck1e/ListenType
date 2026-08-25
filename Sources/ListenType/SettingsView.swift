import SwiftUI
import ServiceManagement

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
    @State private var showKey = false
    @State private var isChecking = false
    @State private var checkResult: CheckResult?
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginError: String?

    enum CheckResult {
        case ok(String)
        case failure(String)

        var text: String {
            switch self {
            case .ok(let model): return "✅ Подключение работает (\(model))"
            case .failure(let msg): return "❌ \(msg)"
            }
        }
    }

    var body: some View {
        Form {
            intro

            Section("Приложение") {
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
            }

            Section("Распознавание речи") {
                Picker("Язык:", selection: $settings.language) {
                    Text("Русский").tag("ru")
                    Text("English").tag("en")
                    Text("Автоопределение").tag("auto")
                }
                Text("Распознавание работает локально на Mac. Интернет не нужен.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Очистка текста (ИИ)") {
                Toggle("Включить очистку речевого мусора", isOn: $settings.cleanupEnabled)
                    .disabled(!settings.hasAPIKey)
                    .tint(.green)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("API-ключ")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(showKey ? "Скрыть" : "Показать") { showKey.toggle() }
                            .buttonStyle(.link)
                            .frame(width: 64)
                    }
                    HStack(spacing: 0) {
                        Group {
                            if showKey {
                                TextField("", text: $settings.apiKey)
                            } else {
                                SecureField("", text: $settings.apiKey)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1)
                        .clipped()
                        .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Модель (например, z-ai/glm-5.2:free)")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 0) {
                        TextField("", text: $settings.model)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1)
                            .clipped()
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Сервер (например, https://openrouter.ai/api/v1)")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 0) {
                        TextField("", text: $settings.baseURL)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1)
                            .clipped()
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("Подойдёт любой OpenAI-совместимый сервер.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack {
                    Spacer()
                    VStack(spacing: 6) {
                        Button {
                            checkConnection()
                        } label: {
                            if isChecking {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Проверяю…")
                                }
                            } else {
                                Text("Проверить подключение")
                            }
                        }
                        .disabled(isChecking || !settings.hasAPIKey)

                        if let result = checkResult {
                            Text(result.text)
                                .font(.caption)
                                .foregroundStyle({
                                    if case .ok = result { return Color.green }
                                    return Color.red
                                }())
                                .multilineTextAlignment(.center)
                                .textSelection(.enabled)
                        }
                    }
                    Spacer()
                }
            }

            Section("Горячая клавиша") {
                Picker("Клавиша записи:", selection: $settings.hotkeyRightOnly) {
                    Text("Только правый ⌥ Option (рекомендуется)").tag(true)
                    Text("Любой ⌥ Option").tag(false)
                }
                .pickerStyle(.radioGroup)

                Text("Удерживай клавишу записи — идёт запись.\nОтпусти — текст вставится в активное приложение.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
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
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 700)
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
                    Text("Удерживай ⌥ Option, чтобы начать диктовку")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Text("ListenType распознаёт речь локально и вставляет чистый текст в активное приложение.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0"
    }

    private var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    private func checkConnection() {
        guard let serverURL = URL(string: settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              serverURL.scheme == "http" || serverURL.scheme == "https" else {
            checkResult = .failure("Некорректный адрес сервера")
            return
        }
        isChecking = true
        checkResult = nil
        let cleaner = TextCleaner(apiKey: settings.apiKey, baseURL: serverURL, model: settings.model)
        Task {
            do {
                let answer = try await cleaner.clean("тест связи")
                checkResult = .ok(answer.isEmpty ? settings.model : "\(settings.model), ответ получен")
            } catch {
                checkResult = .failure(error.localizedDescription)
            }
            isChecking = false
        }
    }
}
