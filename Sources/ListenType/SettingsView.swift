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
            Section("Приложение") {
                Toggle("Запускать при входе в macOS", isOn: $launchAtLogin)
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
            }

            Section("Очистка текста (ИИ)") {
                Toggle("Включить очистку речевого мусора", isOn: $settings.cleanupEnabled)
                    .disabled(!settings.hasAPIKey)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Api key:").foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Group {
                            if showKey {
                                TextField("", text: $settings.apiKey)
                            } else {
                                SecureField("", text: $settings.apiKey)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: .infinity)

                        Button(showKey ? "Скрыть" : "Показать") { showKey.toggle() }
                            .buttonStyle(.link)
                            .frame(width: 64, alignment: .trailing)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Модель:").foregroundStyle(.secondary)
                    TextField("например, z-ai/glm-5.2:free", text: $settings.model)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Сервер:").foregroundStyle(.secondary)
                    TextField("https://openrouter.ai/api/v1", text: $settings.baseURL)
                        .textFieldStyle(.roundedBorder)
                }

                Text("Бесплатный ключ: console.groq.com/keys. Подойдёт любой OpenAI-совместимый сервер — поменяй «Сервер» и «Модель».")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 480)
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
