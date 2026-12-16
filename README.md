# ListenType

Диктовка для macOS: удерживаешь или нажимаешь горячую клавишу — говоришь — чистый текст вставляется в активное приложение.

Распознавание речи работает **полностью локально и офлайн** (whisper.cpp + Metal), интернет нужен только для однократного скачивания выбранной модели Whisper.

## Возможности

- **Hold-to-talk и Toggle**: удерживай ⌥ Option для записи или переключись в режим «нажал — говоришь — нажал»
- **Локальное распознавание**: whisper.cpp v1.9.3, Metal GPU, приватно и офлайн (~0.4 сек на 3 сек речи)
- **Выбор модели**: `tiny`, `base`, `small`, `medium`, `large-v3-turbo-q5_0` — скачивание и переключение прямо из настроек
- **Локальная постобработка**: автоматическая очистка непроизнесённых тегов Whisper (`[музыка]`, `(аплодисменты)`) и лишних пробелов
- **Выбор микрофона и HUD**: индикатор уровня звука во время записи, история последних 10 диктовок в меню-баре
- **Вставка куда угодно**: буфер обмена + синтетический ⌘V в активное приложение, буфер восстанавливается
- **Настройки**: язык распознавания (ru/en/auto), модель Whisper, микрофон, сторона ⌥, режим записи, звуковой сигнал, автозапуск при входе

## Windows

Для Windows 11 x64 есть отдельная версия ListenType. [Запуск и сборка](Windows/README.md).

## Установка

1. Скачай `ListenType-*.zip` из [релизов](../../releases), распакуй, перетащи `ListenType.app` в `/Applications`
2. Приложение не нотаризовано, поэтому при первом запуске:
   - **правый клик** по `ListenType.app` → **«Открыть»** → подтвердить «Открыть»
   - либо Системные настройки → Конфиденциальность и безопасность → «Открыть всё равно»
   - либо в терминале: `xattr -cr /Applications/ListenType.app`
3. Выдай разрешения:
   - **Универсальный доступ** — для вставки текста (Системные настройки → Конфиденциальность)
   - **Микрофон**

## Сборка из исходников

Требуется macOS 13+, Xcode 15+ (Swift 6), модель whisper (статические библиотеки `Vendor/lib` уже включены в репозиторий):

```bash
git clone --recurse-submodules https://github.com/j2ck1e/ListenType.git
cd ListenType
./Scripts/download-model.sh small        # или скачай модель прямо из окна Настроек
swift build && ./Scripts/make-app.sh     # debug / .app бандл
./Scripts/make-release.sh                # дистрибутивный zip с моделью внутри
```

## Архитектура

```
Sources/ListenType/
  main.swift                 — точка входа (NSApplication accessory)
Sources/ListenTypeCore/
  AppDelegate.swift          — пайплайн idle→recording→transcribe→paste и меню-бар
  HotKeyManager.swift        — глобальный монитор клавиш (hold-to-talk и toggle, левый/правый ⌥)
  AudioRecorder.swift        — AVAudioEngine tap + выбор микрофона + downmix и ресемплинг в 16 кГц моно
  Transcriber.swift          — whisper.cpp C API, модель грузится один раз
  WhisperModel.swift         — каталог моделей Whisper и загрузчик с прогрессом
  TextPostProcessor.swift    — локальная rule-based очистка артефактов и пробелов
  HistoryStore.swift         — история последних 10 диктовок в памяти
  Paster.swift               — clipboard + CGEvent ⌘V, восстановление буфера
  HUDController.swift        — плашка статуса сверху экрана с индикатором уровня звука
  SettingsStore.swift        — UserDefaults
  SettingsView.swift         — окно настроек на SwiftUI
Tests/ListenTypeTests/       — unit-тесты (аудио, постобработка, история, горячая клавиша)
Scripts/
  download-model.sh          — модели tiny/base/small/medium/large-v3-turbo-q5_0 из HuggingFace
  make-app.sh                — сборка ListenType.app, ad-hoc подпись со стабильным DR
  make-release.sh            — zip для релиза, модель упакована внутрь бандла
Vendor/whisper.cpp           — submodule (v1.9.3)
```

Приложение accessory-типа (`LSUIElement`), не имеет Dock-иконки. Подпись ad-hoc со стабильной designated requirement — TCC-права переживают пересборки.

## Лицензии

- Код ListenType — MIT
- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) — MIT
- Модели Whisper — MIT
