# ListenType

Диктовка для macOS: удерживаешь горячую клавишу — говоришь — отпускаешь — чистый текст вставляется в активное приложение.

Распознавание речи работает **локально** (whisper.cpp + Metal), интернет нужен только для ИИ-очистки текста.

## Возможности

- **Hold-to-talk**: удерживай правый ⌥ Option, говори, отпусти — текст вставлен
- **Локальное распознавание**: whisper.cpp v1.9.3, Metal GPU, приватно и офлайн (~0.4 сек на 3 сек речи)
- **ИИ-очистка**: убирает «эээ», «ну», «короче», пустые вводные, расставляет пунктуацию. Любой OpenAI-совместимый сервер: Groq, OpenRouter, локальный Ollama
- **Вставка куда угодно**: буфер обмена + синтетический ⌘V в активное приложение, буфер восстанавливается
- **Настройки**: язык распознавания (ru/en/auto), сервер и модель очистки, сторона ⌥, автозапуск при входе

## Установка

1. Скачай `ListenType-*.zip` из [релизов](../../releases), распакуй, перетащи `ListenType.app` в `/Applications`
2. Приложение не нотаризовано, поэтому при первом запуске:
   - **правый клик** по `ListenType.app` → **«Открыть»** → подтвердить «Открыть»
   - либо Системные настройки → Конфиденциальность и безопасность → «Открыть всё равно»
   - либо в терминале: `xattr -cr /Applications/ListenType.app`
3. Выдай разрешения:
   - **Универсальный доступ** — для вставки текста (Системные настройки → Конфиденциальность)
   - **Микрофон**
4. В настройках (иконка микрофона в меню баре → Настройки…) укажи ключ провайдера для ИИ-очистки:
   - [Groq](https://console.groq.com/keys) — бесплатно и быстро (не работает из некоторых регионов)
   - [OpenRouter](https://openrouter.ai/keys) — есть бесплатные модели (`z-ai/glm-5.2:free`, `google/gemma-4-31b-it:free`)
   - Локальный [Ollama](https://ollama.com) — без интернета: сервер `http://localhost:11434/v1`, модель `gemma3:4b`, ключ любой непустой
5. Жми «Проверить подключение» до ✅

Без настроенной очистки всё работает: вставляется сырой текст с паразитами.

## Сборка из исходников

Требуется macOS 13+, Xcode 15+ (Swift 6), CMake, модель whisper:

```bash
git clone --recurse-submodules https://github.com/j2ck1e/ListenType.git
cd ListenType
brew install cmake
./Scripts/download-model.sh small        # ~481МБ → ~/Library/Application Support/ListenType/
./Scripts/build-whisper.sh               # статические либы whisper.cpp + Metal
swift build && ./Scripts/make-app.sh     # debug / .app бандл
./Scripts/make-release.sh                # дистрибутивный zip с моделью внутри
```

## Архитектура

```
Sources/ListenType/
  AppDelegate.swift    — пайплайн idle→recording→transcribe→clean→paste
  HotKeyManager.swift  — глобальный монитор клавиш (различает левый/правый ⌥ по keyCode)
  AudioRecorder.swift  — AVAudioEngine tap (нативный формат) + ресемплинг в 16 кГц моно
  Transcriber.swift    — whisper.cpp C API, модель грузится один раз
  TextCleaner.swift    — OpenAI-совместимый chat/completions
  Paster.swift         — clipboard + CGEvent ⌘V, восстановление буфера
  HUDController.swift  — плашка статуса сверху экрана
  SettingsStore.swift  — UserDefaults + Keychain
Scripts/
  build-whisper.sh     — cmake: libwhisper/libggml статически, Metal зашит внутрь
  download-model.sh    — модели tiny/base/small/medium из HuggingFace
  make-app.sh          — сборка ListenType.app, ad-hoc подпись со стабильным DR
  make-release.sh      — zip для релиза, модель упакована внутрь бандла
Vendor/whisper.cpp     — submodule (v1.9.3)
```

Приложение accessory-типа (`LSUIElement`), не имеет Dock-иконки. Подпись ad-hoc со стабильной designated requirement — TCC-права переживают пересборки.

## Лицензии

- Код ListenType — MIT
- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) — MIT
- Модели Whisper — MIT
