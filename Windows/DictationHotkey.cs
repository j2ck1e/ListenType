namespace ListenType;

internal sealed record DictationHotkey(Keys Value)
{
    public const Keys RightCtrlAlt = Keys.RControlKey | Keys.Alt;
    public const string CustomChoice = "Другое сочетание…";

    public static bool IsRightModifier(Keys value) => value is Keys.RControlKey or Keys.RMenu or RightCtrlAlt;

    public static bool CanRegister(Keys value)
    {
        Keys key = value & Keys.KeyCode;
        Keys modifiers = value & Keys.Modifiers;
        if ((modifiers & ~(Keys.Control | Keys.Alt | Keys.Shift)) != 0 ||
            (key is Keys.F4 or Keys.F6) && modifiers.HasFlag(Keys.Alt) ||
            key == Keys.F10 && modifiers == Keys.Shift)
            return false;

        if (key is >= Keys.F1 and <= Keys.F11 or >= Keys.F13 and <= Keys.F24)
            return true;

        return (key is >= Keys.A and <= Keys.Z or >= Keys.D0 and <= Keys.D9) &&
            modifiers is (Keys.Control | Keys.Shift) or (Keys.Control | Keys.Alt) or
                (Keys.Alt | Keys.Shift) or (Keys.Control | Keys.Alt | Keys.Shift);
    }

    public static bool IsHeld(Keys value)
    {
        if (value == RightCtrlAlt) return Native.IsDown(Keys.RControlKey) && Native.IsDown(Keys.RMenu);
        return Native.IsDown(value & Keys.KeyCode) &&
            (!value.HasFlag(Keys.Control) || Native.IsDown(Keys.ControlKey)) &&
            (!value.HasFlag(Keys.Alt) || Native.IsDown(Keys.Menu)) &&
            (!value.HasFlag(Keys.Shift) || Native.IsDown(Keys.ShiftKey));
    }

    public override string ToString()
    {
        if (Value == RightCtrlAlt) return "Правый Ctrl + правый Alt";
        if (Value == Keys.RControlKey) return "Правый Ctrl";
        if (Value == Keys.RMenu) return "Правый Alt";

        string combination = "";
        if (Value.HasFlag(Keys.Control)) combination += "Ctrl + ";
        if (Value.HasFlag(Keys.Alt)) combination += "Alt + ";
        if (Value.HasFlag(Keys.Shift)) combination += "Shift + ";
        Keys key = Value & Keys.KeyCode;
        return combination + (key is >= Keys.D0 and <= Keys.D9 ? (key - Keys.D0).ToString() : key.ToString());
    }
}

internal sealed class RightModifierHotkey : IDisposable
{
    private readonly System.Windows.Forms.Timer delay = new() { Interval = 180 };
    private readonly HashSet<Keys> pressed = [];
    private readonly Action activate;
    private readonly Action<bool> release;
    private Keys shortcut;
    private bool toggle;
    private bool armed;
    private bool fired;
    private bool blocked;

    public RightModifierHotkey(Action activate, Action<bool> release)
    {
        this.activate = activate;
        this.release = release;
        delay.Tick += (_, _) =>
        {
            delay.Stop();
            if (!armed || !DictationHotkey.IsHeld(shortcut)) return;
            fired = true;
            activate();
        };
    }

    public void Configure(Keys value, bool toggleMode)
    {
        delay.Stop();
        shortcut = value;
        toggle = toggleMode;
        pressed.Clear();
        armed = fired = blocked = false;
    }

    private bool IsPart(Keys key) => shortcut == DictationHotkey.RightCtrlAlt
        ? key is Keys.RControlKey or Keys.RMenu : key == shortcut;

    public void HandleKey(Keys key, bool keyDown)
    {
        if (!(keyDown ? pressed.Add(key) : pressed.Remove(key))) return;
        if (!pressed.Any(IsPart))
        {
            Finish(cancel: false);
            blocked = false;
        }
        else if (pressed.Any(held => !IsPart(held)))
        {
            blocked = true;
            Finish(cancel: true);
        }
        else if (!keyDown)
        {
            blocked = true;
            Finish(cancel: false);
        }
        else if (!blocked && !armed && (shortcut != DictationHotkey.RightCtrlAlt || pressed.Count == 2))
        {
            armed = true;
            if (!toggle) delay.Start();
        }
    }

    private void Finish(bool cancel)
    {
        if (!armed) return;
        delay.Stop();
        armed = false;
        if (toggle && !cancel) activate();
        if (fired) release(cancel);
        fired = false;
    }

    public void Dispose() => delay.Dispose();
}

internal sealed class HotkeyPicker : Form
{
    private readonly ComboBox key = new() { DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };
    private readonly CheckBox ctrl = new() { Text = "Ctrl", AutoSize = true };
    private readonly CheckBox alt = new() { Text = "Alt", AutoSize = true };
    private readonly CheckBox shift = new() { Text = "Shift", AutoSize = true };
    private readonly Label hint = new() { AutoSize = true, Dock = DockStyle.Fill };
    private readonly Button select = new() { Text = "Выбрать", AutoSize = true };

    public Keys Shortcut { get; private set; }

    public HotkeyPicker(Keys initial)
    {
        Text = "Сочетание для диктовки";
        AutoScaleMode = AutoScaleMode.Dpi;
        StartPosition = FormStartPosition.CenterParent;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        ShowInTaskbar = false;
        MaximizeBox = false;
        MinimizeBox = false;
        ClientSize = new Size(420, 160);

        foreach (Keys value in Enum.GetValues<Keys>().Distinct())
            if (value is >= Keys.F1 and <= Keys.F11 or >= Keys.F13 and <= Keys.F24 or
                >= Keys.A and <= Keys.Z or >= Keys.D0 and <= Keys.D9)
                key.Items.Add(new DictationHotkey(value));

        var modifiers = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill };
        modifiers.Controls.AddRange([ctrl, alt, shift]);

        var cancel = new Button { Text = "Отмена", AutoSize = true, DialogResult = DialogResult.Cancel };
        var buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
        buttons.Controls.AddRange([cancel, select]);

        var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(12) };
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.Controls.Add(modifiers, 0, 0);
        layout.Controls.Add(key, 0, 1);
        layout.Controls.Add(hint, 0, 2);
        layout.Controls.Add(buttons, 0, 3);
        Controls.Add(layout);

        key.SelectedItem = new DictationHotkey(initial & Keys.KeyCode);
        ctrl.Checked = initial.HasFlag(Keys.Control);
        alt.Checked = initial.HasFlag(Keys.Alt);
        shift.Checked = initial.HasFlag(Keys.Shift);
        ctrl.CheckedChanged += (_, _) => UpdateSelection();
        alt.CheckedChanged += (_, _) => UpdateSelection();
        shift.CheckedChanged += (_, _) => UpdateSelection();
        key.SelectedIndexChanged += (_, _) => UpdateSelection();
        select.Click += (_, _) => DialogResult = DialogResult.OK;
        AcceptButton = select;
        CancelButton = cancel;
        UpdateSelection();
    }

    private void UpdateSelection()
    {
        Shortcut = ((DictationHotkey)key.SelectedItem!).Value;
        if (ctrl.Checked) Shortcut |= Keys.Control;
        if (alt.Checked) Shortcut |= Keys.Alt;
        if (shift.Checked) Shortcut |= Keys.Shift;
        select.Enabled = DictationHotkey.CanRegister(Shortcut);
        hint.Text = select.Enabled ? $"Выбрано {new DictationHotkey(Shortcut)}"
            : "Выберите свободную F-клавишу или добавьте к букве либо цифре два модификатора.";
    }
}
