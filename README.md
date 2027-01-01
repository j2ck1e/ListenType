# ListenType

Диктовка для macOS и Windows: удерживаешь или нажимаешь горячую клавишу — говоришь — чистый текст вставляется в активное приложение.

Распознавание речи работает **полностью локально и офлайн** (`whisper.cpp` или **Telegram TinyASR**), интернет нужен только для однократного скачивания выбранной модели.

## Возможности

- **Hold-to-talk и Toggle**: удерживай горячую клавишу для записи или переключись в режим «нажал — говоришь — нажал»
- **Два локальных движка**:
  - **Telegram TinyASR** (`en-ru-uk.tzf` + Silero VAD + `tinylid`) — сверхкомпактная модель (~39 МБ), быстрая работа на CPU с автоопределением языка
  - **whisper.cpp v1.9.3** (`tiny`, `base`, `small`, `medium`, `large-v3-turbo-q5_0`) — Metal GPU на macOS, NVIDIA CUDA / CPU на Windows
- **Управление моделями в настройках**: скачивание с прогрессом, просмотр занятого места и удаление любых загруженных моделей
- **Локальная постобработка**: автоматическая очистка непроизнесённых тегов (`[музыка]`, `(аплодисменты)`) и лишних пробелов
- **Выбор микрофона и HUD**: индикатор уровня звука во время записи, история последних 10 диктовок в меню-баре / трее
- **Вставка куда угодно**: буфер обмена + синтетическая вставка в активное приложение с восстановлением буфера

## Установка (macOS)

1. Скачай `ListenType-*-macos-arm64.zip` из [релизов](../../releases), распакуй и перетащи `ListenType.app` в `/Applications`
2. Приложение не нотаризовано, поэтому при первом запуске:
   - **правый клик** по `ListenType.app` → **«Открыть»** → подтвердить «Открыть»
   - либо в терминале: `xattr -cr /Applications/ListenType.app`
3. Выдай разрешения:
   - **Универсальный доступ** — для вставки текста (Системные настройки → Конфиденциальность)
   - **Микрофон**
4. В окне **Настройки…** выбери модель (например, `TinyASR Telegram` или `Whisper Small`) и нажми **«Скачать модель»**.

## Windows

Отдельное нативное приложение для Windows 11 x64 (`.NET 10`, CUDA / CPU + TinyASR) находится в папке [Windows/](Windows/README.md).

## Сборка из исходников (macOS)

Требуется macOS 13+, Xcode 15+ (Swift 6), CMake и Rust (для `tinyasr`):

```bash
git clone --recurse-submodules https://github.com/j2ck1e/ListenType.git
cd ListenType
./Scripts/build-whisper.sh               # статические либы whisper.cpp + Metal
./Scripts/build-tinyasr.sh               # статическая либа Telegram TinyASR (Rust C API)
swift test                               # unit-тесты
./Scripts/make-app.sh                    # сборка ListenType.app
./Scripts/make-release.sh                # дистрибутивный zip
```

## Архитектура

```
Sources/ListenType/
  main.swift                 — точка входа macOS (NSApplication accessory)
Sources/ListenTypeCore/
  AppDelegate.swift          — пайплайн idle→recording→transcribe→paste и меню-бар
  HotKeyManager.swift        — глобальный монитор клавиш (hold-to-talk и toggle, левый/правый ⌥)
  AudioRecorder.swift        — AVAudioEngine tap + выбор микрофона + downmix и ресемплинг в 16 кГц моно
  Transcriber.swift          — унифицированный локальный движок (whisper.cpp + TinyASR)
  WhisperModel.swift         — каталог моделей (TinyASR + Whisper), загрузчик и удаление моделей
  GzipDecompressor.swift     — потоковая распаковка .gz моделей (zlib)
  TinyASRWordParser.swift    — сборка текста из JSON-вывода TinyASR
  TextPostProcessor.swift    — локальная rule-based очистка артефактов и пробелов
  HistoryStore.swift         — история последних 10 диктовок в памяти
  Paster.swift               — clipboard + CGEvent ⌘V, восстановление буфера
  HUDController.swift        — плашка статуса сверху экрана с индикатором уровня звука
  SettingsStore.swift        — UserDefaults
  SettingsView.swift         — окно настроек на SwiftUI
Tests/ListenTypeTests/       — unit-тесты (аудио, TinyASR, постобработка, история, горячая клавиша)
Windows/                     — нативное приложение для Windows 11 x64 (C# + whisper.cpp + TinyASR)
Scripts/
  build-whisper.sh           — сборка libwhisper/libggml (Metal)
  build-tinyasr.sh           — сборка libtinyasr.a (C API)
  download-model.sh          — консольная загрузка моделей Whisper
  make-app.sh                — сборка ListenType.app, ad-hoc подпись со стабильным DR
  make-release.sh            — zip для релиза
Vendor/whisper.cpp           — submodule (v1.9.3)
Vendor/tinyasr               — исходники Telegram TinyASR (Rust, Apache-2.0)
```

## Лицензии

- Код ListenType — MIT
- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) — MIT
- [tinyasr](https://github.com/dkaraush/tinyasr) — Apache-2.0
- Модели Whisper — MIT
- Модели [TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) — Apache-2.0
