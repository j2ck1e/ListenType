using System.Text.Json;
using Microsoft.Win32;
using NAudio.CoreAudioApi;

namespace ListenType;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        ApplicationConfiguration.Initialize();
        using var instance = new Mutex(true, @"Local\ListenType.Windows", out bool first);
        if (!first)
        {
            MessageBox.Show("ListenType уже запущен. Откройте его через значок в области уведомлений.", "ListenType");
            return;
        }

        using var app = new ListenTypeWindow();
        Application.Run(app);
    }
}

internal sealed record Preferences(
    string Model = "base", string Language = "ru", string Microphone = "",
    Keys Key = Keys.F8, bool Toggle = false, bool Clean = true, bool Sound = false, bool CpuOnly = false);

internal sealed class ListenTypeWindow : Form
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private readonly ComboBox model = Choice();
    private readonly ComboBox language = Choice();
    private readonly ComboBox microphone = Choice();
    private readonly ComboBox key = Choice();
    private readonly ComboBox accelerator = Choice();
    private readonly CheckBox toggle = new() { Text = "Нажатие запускает и останавливает запись", AutoSize = true };
    private readonly CheckBox clean = new() { Text = "Убирать шумовые пометки и лишние пробелы", AutoSize = true };
    private readonly CheckBox sound = new() { Text = "Звуковой сигнал", AutoSize = true };
    private readonly CheckBox startup = new() { Text = "Запускать при входе в Windows", AutoSize = true };
    private readonly Button download = new() { Text = "Скачать модель", AutoSize = true };
    private readonly Button deleteModel = new() { Text = "Удалить модель", AutoSize = true };
    private readonly ProgressBar downloadProgress = ProgressIndicator();
    private readonly Label downloadedSummary = new() { AutoSize = true, MaximumSize = new Size(380, 0), ForeColor = SystemColors.GrayText };
    private readonly Label status = new() { AutoSize = true, MaximumSize = new Size(500, 0) };
    private readonly NotifyIcon tray;
    private readonly Icon trayLight = LoadIcon("TrayLight");
    private readonly Icon trayDark = LoadIcon("TrayDark");
    private readonly Icon trayRecording = LoadIcon("TrayRecording");
    private readonly Icon trayProcessing = LoadIcon("TrayProcessing");
    private readonly Label modelLoad = new() { AutoSize = true, Text = "Модель не загружена" };
    private readonly ProgressBar modelLoadProgress = ProgressIndicator(ProgressBarStyle.Continuous);
    private readonly Label backend = new() { AutoSize = true, Text = "—" };
    private readonly ProgressBar backendProgress = ProgressIndicator();
    private readonly WhisperSession engine = new();
    private Task preparation = Task.CompletedTask;
    private CancellationTokenSource? preparationCancellation;
    private string? preparationMessage;
    private readonly ToolStripMenuItem history = new("Последние диктовки");
    private readonly Queue<string> recent = new();
    private readonly DictationHud hud = new();
    private readonly RightModifierHotkey rightHotkey;
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 30 };
    private readonly CancellationTokenSource lifetime = new();
    private readonly MMDeviceEnumerator devices = new();
    private Preferences preferences = new();
    private Recording? recording;
    private bool registered;
    private int hotkeyId;
    private bool choosingHotkey;
    private bool stopping;
    private bool busy;
    private bool exiting;
    private bool cancelRecording;
    private Keys pendingHotkey;
    private Keys recordingKey;
    private static string SettingsFile => Path.Combine(Whisper.Data, "settings.json");

    private sealed record ModelChoice(string Id, string Label)
    {
        public override string ToString() => Label;
    }

    public ListenTypeWindow()
    {
        rightHotkey = new RightModifierHotkey(ActivateHotkey, ReleaseRightHotkey);
        Text = "ListenType 0.5.1";
        Icon = LoadIcon("ListenType");
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(580, 620);
        MinimumSize = new Size(500, 560);
        StartPosition = FormStartPosition.CenterScreen;

        var menu = new ContextMenuStrip();
        menu.Items.Add("Настройки", null, (_, _) => OpenSettings());
        menu.Items.Add(history);
        menu.Items.Add("Выход", null, async (_, _) => await ExitAsync());
        tray = new NotifyIcon { Text = "ListenType", Icon = IdleIcon(), ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => OpenSettings();
        RefreshHistory();

        var layout = new TableLayoutPanel { Dock = DockStyle.Fill, AutoScroll = true, ColumnCount = 2, Padding = new Padding(16) };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        Controls.Add(layout);

        foreach (string id in Whisper.Models)
            model.Items.Add(new ModelChoice(id, Whisper.DisplayName(id)));
        language.Items.AddRange(["ru", "en", "auto"]);
        accelerator.Items.AddRange(["Авто (NVIDIA CUDA)", "Только CPU"]);
        Keys[] shortcuts = [Keys.F6, Keys.F7, Keys.F8, Keys.F9, Keys.F10, Keys.F11,
            Keys.RControlKey, Keys.RMenu, DictationHotkey.RightCtrlAlt,
            Keys.Control | Keys.Alt | Keys.F8, Keys.Control | Keys.Shift | Keys.F8];
        foreach (Keys shortcut in shortcuts) key.Items.Add(new DictationHotkey(shortcut));
        key.Items.Add(DictationHotkey.CustomChoice);

        var modelButtons = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.LeftToRight, WrapContents = false, Margin = new Padding(0) };
        modelButtons.Controls.Add(download);
        modelButtons.Controls.Add(deleteModel);

        AddRow(layout, "Модель", model);
        AddRow(layout, "", modelButtons);
        AddRow(layout, "", downloadProgress);
        AddRow(layout, "Загружены", downloadedSummary);
        AddRow(layout, "Загрузка модели", modelLoad);
        AddRow(layout, "", modelLoadProgress);
        AddRow(layout, "Язык", language);
        AddRow(layout, "Ускорение", accelerator);
        AddRow(layout, "Распознавание", backend);
        AddRow(layout, "", backendProgress);
        AddRow(layout, "Микрофон", microphone);
        AddRow(layout, "Горячая клавиша", key);
        foreach (var control in new Control[] { toggle, clean, sound, startup })
            AddRow(layout, "", control);
        var save = new Button { Text = "Применить", AutoSize = true };
        AddRow(layout, "", save);
        layout.Controls.Add(status, 0, layout.RowCount++);
        layout.SetColumnSpan(status, 2);

        try
        {
            if (File.Exists(SettingsFile))
                preferences = JsonSerializer.Deserialize<Preferences>(File.ReadAllText(SettingsFile)) ?? new();
            using var run = Registry.CurrentUser.OpenSubKey(RunKey);
            startup.Checked = run?.GetValue("ListenType") != null;
        }
        catch (Exception error) { ShowStatus($"Не удалось загрузить настройки. {error.Message}"); }

        string initialModel = Whisper.Models.Contains(preferences.Model) ? preferences.Model : "base";
        model.SelectedItem = model.Items.Cast<ModelChoice>().First(item => item.Id == initialModel);
        language.SelectedItem = language.Items.Contains(preferences.Language) ? preferences.Language : "ru";
        Keys initialKey = preferences.Key;
        if (!DictationHotkey.IsRightModifier(initialKey) && !DictationHotkey.CanRegister(initialKey)) initialKey = Keys.F8;
        SelectHotkey(initialKey);
        preferences = preferences with { Model = SelectedModelId(), Language = (string)language.SelectedItem, Key = initialKey };
        accelerator.SelectedIndex = preferences.CpuOnly ? 1 : 0;
        toggle.Checked = preferences.Toggle;
        clean.Checked = preferences.Clean;
        sound.Checked = preferences.Sound;
        RefreshMicrophones(preferences.Microphone);
        UpdateModelControls();
        model.SelectedIndexChanged += (_, _) => UpdateModelControls();
        key.SelectionChangeCommitted += (_, _) =>
        {
            if (key.SelectedItem is string) ChooseCustomHotkey();
        };
        key.SelectedIndexChanged += (_, _) =>
        {
            if (key.SelectedItem is DictationHotkey shortcut) pendingHotkey = shortcut.Value;
        };
        save.Click += (_, _) => SavePreferences();
        download.Click += async (_, _) => await DownloadAsync();
        deleteModel.Click += async (_, _) => await DeleteModelAsync();

        Shown += (_, _) =>
        {
            if (!TryRegisterShortcut(preferences.Key, preferences.Toggle)) ShowHotkeyUnavailable(preferences.Key);
            else if (Whisper.IsModelDownloaded(preferences.Model) && status.Text.Length == 0) Hide();
            PrepareModel();
        };
        FormClosing += (_, args) =>
        {
            if (exiting || args.CloseReason == CloseReason.WindowsShutDown) return;
            args.Cancel = true;
            Hide();
        };
        timer.Tick += (_, _) =>
        {
            hud.HideIfTargetChanged();
            if (recording is null || stopping) return;
            hud.SetLevel(recording.Level);
            if (Native.IsDown(Keys.Escape))
            {
                cancelRecording = true;
                StopRecording();
            }
            else if (!preferences.Toggle && !DictationHotkey.IsHeld(recordingKey)) StopRecording();
        };
    }

    private string SelectedModelId() => ((ModelChoice)model.SelectedItem!).Id;

    private static Icon LoadIcon(string name)
    {
        using var stream = typeof(ListenTypeWindow).Assembly.GetManifestResourceStream($"ListenType.Icons.{name}.ico");
        using var icon = new Icon(stream!);
        return (Icon)icon.Clone();
    }

    private Icon IdleIcon()
    {
        const string personalize = @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
        return Registry.GetValue(personalize, "SystemUsesLightTheme", 0) is 1 ? trayLight : trayDark;
    }

    private void PrepareModel()
    {
        preparationCancellation?.Cancel();
        if (!Whisper.IsModelDownloaded(preferences.Model))
        {
            ClearPreparation("Модель не загружена");
            return;
        }

        var job = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        preparationCancellation = job;
        preparation = PrepareModelAsync(preferences, job);
    }

    private async Task PrepareModelAsync(Preferences settings, CancellationTokenSource job)
    {
        try
        {
            await engine.PrepareAsync(settings.Model, !settings.CpuOnly, progress =>
            {
                if (!job.IsCancellationRequested) ShowPreparation(Whisper.ShortName(settings.Model), progress);
            }, job.Token);
        }
        catch (OperationCanceledException) when (job.IsCancellationRequested) { }
        catch (Exception error)
        {
            if (!exiting && !job.IsCancellationRequested)
            {
                ClearPreparation("Ошибка загрузки модели");
                Notify(error.Message);
            }
        }
        finally
        {
            if (preparationCancellation == job) preparationCancellation = null;
            job.Dispose();
        }
    }

    private void ShowPreparation(string name, WhisperProgress progress)
    {
        switch (progress.Stage)
        {
            case WhisperStage.DetectingCuda:
            case WhisperStage.StartingCpu:
            case WhisperStage.CudaUnavailable:
                modelLoad.Text = $"Ожидание загрузки {name}…";
                backend.Text = progress.Stage switch
                {
                    WhisperStage.DetectingCuda => "Поиск GPU NVIDIA…",
                    WhisperStage.CudaUnavailable => "CUDA недоступна · переход на CPU…",
                    _ => "Подготовка CPU…"
                };
                break;
            case WhisperStage.ReadingModel:
                modelLoad.Text = $"Загрузка {name} · {progress.Percent}%";
                modelLoadProgress.Value = progress.Percent;
                if (progress.Cuda) backend.Text = "GPU NVIDIA обнаружен";
                break;
            case WhisperStage.InitializingCuda:
            case WhisperStage.InitializingCpu:
                modelLoad.Text = $"Файл модели {name} прочитан";
                if (progress.Stage == WhisperStage.InitializingCuda) backend.Text = "Инициализация CUDA…";
                else backend.Text = "Инициализация CPU…";
                break;
            case WhisperStage.WarmingCuda:
                modelLoad.Text = $"Модель {name} загружена";
                backend.Text = "Пробное вычисление CUDA…";
                break;
            case WhisperStage.Ready:
                modelLoad.Text = $"Модель {name} загружена";
                backend.Text = progress.Device;
                break;
        }

        bool reading = progress.Stage == WhisperStage.ReadingModel;
        bool ready = progress.Stage == WhisperStage.Ready;
        modelLoadProgress.Visible = reading;
        backendProgress.Visible = !reading && !ready;
        preparationMessage = ready ? null : reading ? modelLoad.Text : backend.Text;
        tray.Text = $"ListenType · {preparationMessage ?? backend.Text}";
        hud.SetProcessingCaption(preparationMessage ?? "Распознавание…");
    }

    private void ClearPreparation(string message)
    {
        preparationMessage = null;
        modelLoad.Text = message;
        backend.Text = "—";
        modelLoadProgress.Visible = false;
        backendProgress.Visible = false;
        tray.Text = $"ListenType · {message}";
        hud.SetProcessingCaption(message);
    }

    private static ComboBox Choice() => new() { DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };

    private static ProgressBar ProgressIndicator(ProgressBarStyle style = ProgressBarStyle.Marquee) => new()
    {
        Dock = DockStyle.Fill, Height = 8, Style = style, Visible = false
    };

    private static void AddRow(TableLayoutPanel panel, string label, Control control)
    {
        int row = panel.RowCount++;
        panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        panel.Controls.Add(new Label { Text = label, AutoSize = true, Anchor = AnchorStyles.Left }, 0, row);
        panel.Controls.Add(control, 1, row);
    }

    private sealed record Microphone(string Id, string Name)
    {
        public override string ToString() => Name;
    }

    private void RefreshMicrophones(string selected)
    {
        microphone.Items.Clear();
        microphone.Items.Add(new Microphone("", "Системный микрофон"));
        try
        {
            foreach (var device in devices.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active))
                using (device) microphone.Items.Add(new Microphone(device.ID, device.FriendlyName));
            if (selected.Length != 0 && !microphone.Items.Cast<Microphone>().Any(item => item.Id == selected))
                microphone.Items.Add(new Microphone(selected, "Выбранный микрофон недоступен"));
        }
        catch (Exception error) { ShowStatus($"Не удалось получить список микрофонов. {error.Message}"); }
        microphone.SelectedItem = microphone.Items.Cast<Microphone>().FirstOrDefault(item => item.Id == selected) ?? microphone.Items[0];
    }

    private void OpenSettings()
    {
        RefreshMicrophones((microphone.SelectedItem as Microphone)?.Id ?? preferences.Microphone);
        UpdateModelControls();
        Show();
        WindowState = FormWindowState.Normal;
        Activate();
    }

    private void SelectHotkey(Keys value)
    {
        var shortcut = new DictationHotkey(value);
        if (!key.Items.Contains(shortcut)) key.Items.Insert(key.Items.Count - 1, shortcut);
        key.SelectedItem = shortcut;
        pendingHotkey = value;
    }

    private void ChooseCustomHotkey()
    {
        Keys initial = DictationHotkey.CanRegister(pendingHotkey) ? pendingHotkey : Keys.Control | Keys.Shift | Keys.F8;
        choosingHotkey = true;
        try
        {
            using var picker = new HotkeyPicker(initial);
            SelectHotkey(picker.ShowDialog(this) == DialogResult.OK ? picker.Shortcut : pendingHotkey);
        }
        finally { choosingHotkey = false; }
    }

    private bool TryRegisterShortcut(Keys shortcut, bool toggleMode)
    {
        bool wasRightModifier = registered && DictationHotkey.IsRightModifier(preferences.Key);
        if (DictationHotkey.IsRightModifier(shortcut))
        {
            if (!wasRightModifier && !Native.WatchKeyboard(Handle)) return false;
            if (registered && !wasRightModifier) Native.Unregister(Handle, hotkeyId);
        }
        else if (!registered || shortcut != preferences.Key)
        {
            int nextId = hotkeyId == 1 ? 2 : 1;
            if (!Native.Register(Handle, nextId, shortcut)) return false;
            if (wasRightModifier) Native.StopWatchingKeyboard();
            else if (registered) Native.Unregister(Handle, hotkeyId);
            hotkeyId = nextId;
        }

        rightHotkey.Configure(shortcut, toggleMode);
        return registered = true;
    }

    private void ShowHotkeyUnavailable(Keys shortcut) => ShowStatus(
        DictationHotkey.IsRightModifier(shortcut)
            ? $"Не удалось включить «{new DictationHotkey(shortcut)}». Выберите другую клавишу."
            : $"Сочетание «{new DictationHotkey(shortcut)}» недоступно в Windows. Выберите другое.");

    private void SavePreferences()
    {
        if (busy) { ShowStatus("Дождитесь окончания диктовки."); return; }
        var updated = new Preferences(SelectedModelId(), (string)language.SelectedItem!,
            ((Microphone)microphone.SelectedItem!).Id, pendingHotkey, toggle.Checked, clean.Checked, sound.Checked, accelerator.SelectedIndex == 1);
        if (!TryRegisterShortcut(updated.Key, updated.Toggle))
        {
            ShowHotkeyUnavailable(updated.Key);
            return;
        }
        bool reload = preferences.Model != updated.Model || preferences.CpuOnly != updated.CpuOnly;
        preferences = updated;
        if (reload) PrepareModel();
        try
        {
            Directory.CreateDirectory(Whisper.Data);
            File.WriteAllText(SettingsFile + ".part", JsonSerializer.Serialize(preferences));
            File.Move(SettingsFile + ".part", SettingsFile, true);
            using var run = Registry.CurrentUser.CreateSubKey(RunKey);
            if (startup.Checked) run.SetValue("ListenType", $"\"{Application.ExecutablePath}\"");
            else run.DeleteValue("ListenType", false);
            ShowStatus(Whisper.IsModelDownloaded(preferences.Model)
                ? $"Настройки сохранены. Горячая клавиша — {new DictationHotkey(preferences.Key)}."
                : "Настройки сохранены. Скачайте выбранную модель.");
        }
        catch (Exception error) { ShowStatus($"Не удалось сохранить настройки. {error.Message}"); }
    }

    private void UpdateModelControls()
    {
        string selected = SelectedModelId();
        bool present = Whisper.IsModelDownloaded(selected);
        bool downloading = downloadCancellation is not null;

        download.Text = present
            ? $"Скачана ({Whisper.FormatSize(Whisper.ModelSizeBytes(selected))})"
            : "Скачать модель";
        download.Enabled = !present && !downloading;
        deleteModel.Enabled = present && !downloading && !busy;
        accelerator.Enabled = !Whisper.IsTinyAsr(selected);

        var installed = Whisper.Models
            .Where(Whisper.IsModelDownloaded)
            .Select(m => $"{Whisper.ShortName(m)} ({Whisper.FormatSize(Whisper.ModelSizeBytes(m))})")
            .ToArray();
        downloadedSummary.Text = installed.Length == 0 ? "Нет загруженных моделей" : string.Join(", ", installed);
    }

    private CancellationTokenSource? downloadCancellation;
    private Task? downloadFinished;

    private async Task DownloadAsync()
    {
        if (downloadCancellation is not null) return;
        string selected = SelectedModelId();
        string label = Whisper.ShortName(selected);
        using var job = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        downloadCancellation = job;
        UpdateModelControls();
        downloadProgress.Style = ProgressBarStyle.Marquee;
        downloadProgress.Visible = true;
        ShowStatus($"Скачивается модель {label}…");
        try
        {
            downloadFinished = Whisper.DownloadAsync(selected, new Progress<int>(percent =>
            {
                if (downloadCancellation == job && !exiting)
                {
                    downloadProgress.Style = ProgressBarStyle.Continuous;
                    downloadProgress.Value = percent;
                    ShowStatus($"Скачивается модель {label} · {percent}%");
                }
            }), job.Token);
            await downloadFinished;
            if (!exiting)
            {
                if (selected == preferences.Model)
                {
                    PrepareModel();
                    ShowStatus($"Модель {label} скачана.");
                }
                else ShowStatus($"Модель {label} скачана. Нажмите «Применить», чтобы выбрать её.");
            }
        }
        catch (OperationCanceledException) when (job.IsCancellationRequested) { }
        catch (Exception error) { if (!exiting) ShowStatus($"Не удалось скачать модель. {error.Message}"); }
        finally
        {
            downloadCancellation = null;
            if (!exiting)
            {
                downloadProgress.Visible = false;
                UpdateModelControls();
            }
        }
    }

    private async Task DeleteModelAsync()
    {
        if (busy || downloadCancellation is not null)
        {
            ShowStatus("Дождитесь окончания текущей операции.");
            return;
        }
        string selected = SelectedModelId();
        if (!Whisper.IsModelDownloaded(selected)) return;
        string label = Whisper.ShortName(selected);

        deleteModel.Enabled = false;
        download.Enabled = false;
        try
        {
            if (selected == preferences.Model)
            {
                preparationCancellation?.Cancel();
                try { await preparation; } catch { }
                await engine.UnloadAsync();
                ClearPreparation("Модель не загружена");
            }
            Whisper.DeleteModel(selected);
            ShowStatus($"Модель {label} удалена.");
        }
        catch (Exception error)
        {
            ShowStatus($"Не удалось удалить модель {label}. {error.Message}");
        }
        finally
        {
            if (!exiting) UpdateModelControls();
        }
    }

    protected override void WndProc(ref Message message)
    {
        if (registered && !exiting)
        {
            bool rightModifier = DictationHotkey.IsRightModifier(preferences.Key);
            if (!rightModifier && message.Msg == Native.HotKeyMessage && message.WParam == hotkeyId)
                ActivateHotkey();
            else if (rightModifier && message.Msg == Native.RawInputMessage &&
                Native.TryReadKeyboard(message.LParam, out Keys pressed, out bool down))
                rightHotkey.HandleKey(pressed, down);
        }
        base.WndProc(ref message);
    }

    private void ActivateHotkey()
    {
        if (exiting || choosingHotkey) return;
        if (!busy) _ = DictateAsync();
        else if (recording is not null && preferences.Toggle) StopRecording();
    }

    private void ReleaseRightHotkey(bool cancel)
    {
        if (recording is null || stopping) return;
        cancelRecording = cancel;
        StopRecording();
    }

    private void StopRecording()
    {
        if (recording is null || stopping) return;
        stopping = true;
        recording.Stop();
    }

    private TaskCompletionSource? dictationFinished;

    private async Task DictateAsync()
    {
        var settings = preferences;
        if (!Whisper.IsModelDownloaded(settings.Model))
        {
            Notify("Скачайте выбранную модель в настройках.");
            return;
        }
        IntPtr target = Native.GetForegroundWindow();
        busy = true;
        UpdateModelControls();
        dictationFinished = new(TaskCreationOptions.RunContinuationsAsynchronously);
        stopping = false;
        cancelRecording = false;
        recordingKey = settings.Key;
        try
        {
            using var mic = settings.Microphone.Length == 0
                ? devices.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Multimedia)
                : devices.GetDevice(settings.Microphone);
            using var session = new Recording(mic);
            session.Start();
            recording = session;
            tray.Icon = trayRecording;
            hud.Display("Запись · Esc отменяет", target, showLevel: true);
            if (settings.Sound) System.Media.SystemSounds.Beep.Play();
            timer.Start();
            await session.Completion;
            recording = null;
            if (cancelRecording || exiting) return;
            float[] samples = session.ToSamples();
            if (samples.Length == 0) return;
            tray.Icon = trayProcessing;
            hud.Display(preparationMessage ?? "Распознавание…", target, showLevel: false);
            string text = await engine.TranscribeAsync(samples, settings.Model, settings.Language, settings.Clean, !settings.CpuOnly,
                progress => { if (!exiting) ShowPreparation(Whisper.ShortName(settings.Model), progress); }, lifetime.Token);
            if (exiting) return;
            if (text.Length == 0) { Notify("Речь не распознана."); return; }
            recent.Enqueue(text);
            if (recent.Count > 10) recent.Dequeue();
            RefreshHistory();
            if (DictationHotkey.IsRightModifier(settings.Key) || (settings.Key & Keys.Modifiers) != 0)
            {
                for (int attempt = 0; attempt < 30 && Native.ModifierDown; attempt++)
                    await Task.Delay(25, lifetime.Token);
            }
            if (!Native.Insert(target, text)) Notify("Текст доступен в меню «Последние диктовки».");
            if (settings.Sound) System.Media.SystemSounds.Asterisk.Play();
        }
        catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
        catch (Exception error)
        {
            if (!exiting)
            {
                if (preparationMessage is not null) ClearPreparation("Ошибка загрузки модели");
                Notify($"Ошибка диктовки. {error.Message}");
            }
        }
        finally
        {
            timer.Stop();
            hud.Hide();
            tray.Icon = IdleIcon();
            recording = null;
            busy = false;
            if (!exiting) UpdateModelControls();
            dictationFinished.TrySetResult();
        }
    }

    private void RefreshHistory()
    {
        foreach (ToolStripItem item in history.DropDownItems.Cast<ToolStripItem>().ToArray())
            item.Dispose();
        history.DropDownItems.Clear();
        foreach (string text in recent.Reverse())
        {
            string preview = text.ReplaceLineEndings(" ");
            if (preview.Length > 75) preview = preview[..75] + "…";
            history.DropDownItems.Add(preview, null, (_, _) =>
            {
                try { Clipboard.SetText(text); }
                catch (System.Runtime.InteropServices.ExternalException error) { Notify($"Буфер обмена недоступен. {error.Message}"); }
            });
        }
        history.Enabled = recent.Count != 0;
    }

    private void Notify(string message)
    {
        ShowStatus(message);
        if (!Visible && !Native.IsFullscreen(Native.GetForegroundWindow()))
            tray.ShowBalloonTip(3500, "ListenType", message, ToolTipIcon.Info);
    }

    private void ShowStatus(string message) => status.Text = message;

    private async Task ExitAsync()
    {
        if (exiting) return;
        exiting = true;
        lifetime.Cancel();
        StopRecording();
        if (dictationFinished is not null) await dictationFinished.Task;
        await preparation;
        if (downloadFinished is not null)
        {
            try { await downloadFinished; }
            catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
            catch (Exception error) { System.Diagnostics.Trace.TraceError(error.ToString()); }
        }
        Close();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            if (registered && IsHandleCreated)
            {
                if (DictationHotkey.IsRightModifier(preferences.Key)) Native.StopWatchingKeyboard();
                else Native.Unregister(Handle, hotkeyId);
            }
            rightHotkey.Dispose();
            tray.Visible = false;
            tray.ContextMenuStrip?.Dispose();
            tray.Dispose();
            trayLight.Dispose();
            trayDark.Dispose();
            trayRecording.Dispose();
            trayProcessing.Dispose();
            Icon?.Dispose();
            engine.Dispose();
            timer.Dispose();
            hud.Dispose();
            devices.Dispose();
            lifetime.Dispose();
        }
        base.Dispose(disposing);
    }
}

internal sealed class DictationHud : Form
{
    private readonly Label caption = new() { AutoSize = false, Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleCenter, ForeColor = Color.White };
    private readonly ProgressBar level = new() { Dock = DockStyle.Bottom, Height = 5 };
    private IntPtr targetWindow;
    public void SetLevel(int value) => level.Value = Math.Clamp(value, 0, 100);

    public void HideIfTargetChanged()
    {
        if (Visible && targetWindow != Native.GetForegroundWindow()) Hide();
    }

    public void SetProcessingCaption(string message)
    {
        if (Visible && !level.Visible) caption.Text = message;
    }

    public DictationHud()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(30, 31, 35);
        ClientSize = new Size(265, 42);
        Controls.Add(caption);
        Controls.Add(level);
    }

    protected override bool ShowWithoutActivation => true;
    protected override CreateParams CreateParams
    {
        get
        {
            var parameters = base.CreateParams;
            parameters.ExStyle |= 0x08000000; // WS_EX_NOACTIVATE
            return parameters;
        }
    }

    public void Display(string message, IntPtr target, bool showLevel)
    {
        if (target == IntPtr.Zero || Native.GetForegroundWindow() != target || Native.IsFullscreen(target))
        {
            Hide();
            return;
        }

        targetWindow = target;
        var area = Screen.FromHandle(target).WorkingArea;
        caption.Text = message;
        level.Visible = showLevel;
        SetLevel(0);
        Location = new Point(area.Left + (area.Width - Width) / 2, area.Top + 16);
        if (!Visible) Show();
    }
}
