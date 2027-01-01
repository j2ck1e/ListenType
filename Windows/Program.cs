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
    private readonly Label downloadedSummary = new() { AutoSize = true, MaximumSize = new Size(360, 0), ForeColor = SystemColors.GrayText };
    private readonly Label status = new() { AutoSize = true, MaximumSize = new Size(500, 0) };
    private readonly NotifyIcon tray;
    private readonly Icon trayLight = LoadIcon("TrayLight");
    private readonly Icon trayDark = LoadIcon("TrayDark");
    private readonly Icon trayRecording = LoadIcon("TrayRecording");
    private readonly Icon trayProcessing = LoadIcon("TrayProcessing");
    private readonly Label backend = new() { AutoSize = true, Text = "Модель не загружена" };
    private readonly WhisperSession engine = new();
    private Task preparation = Task.CompletedTask;
    private CancellationTokenSource? preparationCancellation;
    private readonly ToolStripMenuItem history = new("Последние диктовки");
    private readonly Queue<string> recent = new();
    private readonly DictationHud hud = new();
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 30 };
    private readonly CancellationTokenSource lifetime = new();
    private readonly MMDeviceEnumerator devices = new();
    private Preferences preferences = new();
    private Recording? recording;
    private bool registered;
    private bool stopping;
    private bool busy;
    private bool exiting;
    private bool cancelRecording;
    private Keys recordingKey;
    private static string SettingsFile => Path.Combine(Whisper.Data, "settings.json");

    private sealed record ModelChoice(string Id, string Label)
    {
        public override string ToString() => Label;
    }

    public ListenTypeWindow()
    {
        Text = "ListenType 0.5.0";
        Icon = LoadIcon("ListenType");
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(580, 560);
        MinimumSize = new Size(500, 540);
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
        key.Items.AddRange([Keys.F6, Keys.F7, Keys.F8, Keys.F9, Keys.F10, Keys.F11, Keys.F12]);

        var modelButtons = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.LeftToRight, WrapContents = false, Margin = new Padding(0) };
        modelButtons.Controls.Add(download);
        modelButtons.Controls.Add(deleteModel);

        AddRow(layout, "Модель", model);
        AddRow(layout, "", modelButtons);
        AddRow(layout, "Загружены", downloadedSummary);
        AddRow(layout, "Язык", language);
        AddRow(layout, "Ускорение", accelerator);
        AddRow(layout, "Распознавание", backend);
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
        key.SelectedItem = key.Items.Contains(preferences.Key) ? preferences.Key : Keys.F8;
        preferences = preferences with { Model = SelectedModelId(), Language = (string)language.SelectedItem, Key = (Keys)key.SelectedItem };
        accelerator.SelectedIndex = preferences.CpuOnly ? 1 : 0;
        toggle.Checked = preferences.Toggle;
        clean.Checked = preferences.Clean;
        sound.Checked = preferences.Sound;
        RefreshMicrophones(preferences.Microphone);
        UpdateModelControls();
        model.SelectedIndexChanged += (_, _) => UpdateModelControls();
        save.Click += (_, _) => SavePreferences();
        download.Click += async (_, _) => await DownloadAsync();
        deleteModel.Click += async (_, _) => await DeleteModelAsync();

        Shown += (_, _) =>
        {
            registered = Native.Register(Handle, preferences.Key);
            if (!registered) ShowStatus($"Клавиша {preferences.Key} занята. Выберите другую.");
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
            if (recording is null || stopping) return;
            hud.SetLevel(recording.Level);
            if (Native.IsDown(Keys.Escape))
            {
                cancelRecording = true;
                StopRecording();
            }
            else if (!preferences.Toggle && !Native.IsDown(recordingKey)) StopRecording();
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
            backend.Text = "Модель не загружена";
            tray.Text = "ListenType";
            return;
        }

        var job = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        preparationCancellation = job;
        backend.Text = "Загрузка модели…";
        preparation = PrepareModelAsync(preferences, job);
    }

    private async Task PrepareModelAsync(Preferences settings, CancellationTokenSource job)
    {
        try
        {
            string device = await engine.PrepareAsync(settings.Model, !settings.CpuOnly, job.Token);
            if (!job.IsCancellationRequested) ShowBackend(device);
        }
        catch (OperationCanceledException) when (job.IsCancellationRequested) { }
        catch (Exception error)
        {
            if (!exiting && !job.IsCancellationRequested)
            {
                backend.Text = "Ошибка загрузки модели";
                Notify(error.Message);
            }
        }
        finally
        {
            if (preparationCancellation == job) preparationCancellation = null;
            job.Dispose();
        }
    }

    private void ShowBackend(string device)
    {
        backend.Text = device;
        tray.Text = $"ListenType · {device}";
    }

    private static ComboBox Choice() => new() { DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };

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

    private void SavePreferences()
    {
        if (busy) { ShowStatus("Дождитесь окончания диктовки."); return; }
        var updated = new Preferences(SelectedModelId(), (string)language.SelectedItem!,
            ((Microphone)microphone.SelectedItem!).Id, (Keys)key.SelectedItem!, toggle.Checked, clean.Checked, sound.Checked, accelerator.SelectedIndex == 1);
        Keys previousKey = preferences.Key;
        if (!registered || updated.Key != previousKey)
        {
            if (registered) Native.Unregister(Handle);
            registered = Native.Register(Handle, updated.Key);
            if (!registered)
            {
                registered = Native.Register(Handle, previousKey);
                ShowStatus($"Клавиша {updated.Key} занята. Выберите другую.");
                return;
            }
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
                ? $"Настройки сохранены. Клавиша диктовки {preferences.Key}."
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
        ShowStatus($"Скачивается модель {label}…");
        try
        {
            downloadFinished = Whisper.DownloadAsync(selected, new Progress<int>(percent =>
            {
                if (downloadCancellation == job && !exiting)
                    ShowStatus($"Скачивается модель {label} · {percent}%");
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
            if (!exiting) UpdateModelControls();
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
                backend.Text = "Модель не загружена";
                tray.Text = "ListenType";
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
        if (message.Msg == Native.HotKeyMessage && message.WParam == 1 && !exiting)
        {
            if (!busy) _ = DictateAsync();
            else if (recording is not null && preferences.Toggle) StopRecording();
        }
        base.WndProc(ref message);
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
            var area = Screen.FromHandle(target).WorkingArea;
            hud.Display("Запись · Esc отменяет", area, showLevel: true);
            if (settings.Sound) System.Media.SystemSounds.Beep.Play();
            timer.Start();
            await session.Completion;
            timer.Stop();
            recording = null;
            if (cancelRecording || exiting) return;
            float[] samples = session.ToSamples();
            if (samples.Length == 0) return;
            tray.Icon = trayProcessing;
            hud.Display("Распознавание…", area, showLevel: false);
            var (text, device) = await engine.TranscribeAsync(samples, settings.Model, settings.Language, settings.Clean, !settings.CpuOnly, lifetime.Token);
            if (exiting) return;
            ShowBackend(device);
            if (text.Length == 0) { Notify("Речь не распознана."); return; }
            recent.Enqueue(text);
            if (recent.Count > 10) recent.Dequeue();
            RefreshHistory();
            if (!Native.Insert(target, text)) Notify("Текст доступен в меню «Последние диктовки».");
            if (settings.Sound) System.Media.SystemSounds.Asterisk.Play();
        }
        catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
        catch (Exception error) { if (!exiting) Notify($"Ошибка диктовки. {error.Message}"); }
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
        if (!Visible) tray.ShowBalloonTip(3500, "ListenType", message, ToolTipIcon.Info);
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
            if (registered && IsHandleCreated) Native.Unregister(Handle);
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
    public void SetLevel(int value) => level.Value = Math.Clamp(value, 0, 100);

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

    public void Display(string message, Rectangle area, bool showLevel)
    {
        caption.Text = message;
        level.Visible = showLevel;
        SetLevel(0);
        Location = new Point(area.Left + (area.Width - Width) / 2, area.Top + 16);
        if (!Visible) Show();
    }
}
