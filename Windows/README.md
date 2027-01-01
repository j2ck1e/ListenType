# ListenType для Windows

Диктовка для Windows 11 x64. ListenType записывает звук с выбранного микрофона, распознаёт речь локально через **whisper.cpp** (CUDA / CPU) или **Telegram TinyASR** (CPU, ~39 МБ) и вводит текст в приложение, где началась запись. Интернет нужен только для скачивания модели.

## Запуск

1. Распакуйте `ListenType-*-windows-x64-cuda.zip` и запустите `ListenType.exe`. .NET уже входит в архив. Для `whisper.cpp` требуется [Microsoft Visual C++ Redistributable x64](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist/).
2. В настройках выберите модель (например, **TinyASR Telegram ~39 МБ** или одну из моделей **Whisper**), скачайте её и нажмите «Применить». Загруженные модели можно в любой момент удалить кнопкой **«Удалить модель»**.
3. Для GPU NVIDIA (Whisper) установите актуальный драйвер NVIDIA — CUDA Runtime и cuBLAS уже входят в CUDA-архив. В строке «Распознавание» отображается активный бэкенд (`CUDA`, `CPU` или `TinyASR · CPU`).
4. Откройте текстовое поле, удерживайте горячую клавишу (`F8`, **Правый Alt**, **Правый Ctrl**, **Правый Ctrl + правый Alt** или произвольное сочетание в настройках) и говорите. Отпустите клавишу для распознавания. В режиме переключения нажмите клавишу второй раз. `Esc` отменяет запись. В полноэкранных играх HUD и уведомления скрываются автоматически.
5. Двойной щелчок по значку в области уведомлений открывает настройки. В меню «Последние диктовки» можно скопировать один из десяти последних результатов.

## Сборка

В **Developer PowerShell for VS** с .NET 10 SDK, Rust (`x86_64-pc-windows-msvc`) и средствами сборки Visual C++ x64:

```powershell
git submodule update --init Vendor/whisper.cpp
.\Windows\Publish.ps1
```

Скрипт устанавливает сборку в `build\ListenType\ListenType.exe` (или собирает архив `build\ListenType-0.5.1-windows-x64-cuda.zip` с флагом `-Zip`, а без CUDA — с `-CpuOnly`). Модели и настройки сохраняются в `%LOCALAPPDATA%\ListenType`.
