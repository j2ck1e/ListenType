using System.Runtime.InteropServices;

namespace ListenType;

internal static class Native
{
    public const int HotKeyMessage = 0x0312;
    public const int RawInputMessage = 0x00FF;
    private const uint NoRepeat = 0x4000;

    public static bool Register(IntPtr window, int id, Keys shortcut)
    {
        uint modifiers = NoRepeat;
        if (shortcut.HasFlag(Keys.Alt)) modifiers |= 0x0001;
        if (shortcut.HasFlag(Keys.Control)) modifiers |= 0x0002;
        if (shortcut.HasFlag(Keys.Shift)) modifiers |= 0x0004;
        return RegisterHotKey(window, id, modifiers, (uint)(shortcut & Keys.KeyCode));
    }

    public static void Unregister(IntPtr window, int id) => UnregisterHotKey(window, id);
    public static bool IsDown(Keys key) => GetAsyncKeyState((int)key) < 0;
    public static bool ModifierDown => IsDown(Keys.ControlKey) || IsDown(Keys.Menu) || IsDown(Keys.ShiftKey) ||
        IsDown(Keys.LWin) || IsDown(Keys.RWin);

    public static bool IsFullscreen(IntPtr window)
    {
        if (SHQueryUserNotificationState(out var state) == 0 &&
            state is NotificationState.Busy or NotificationState.FullscreenDirect3D)
            return true;

        var origin = Point.Empty;
        if (window == IntPtr.Zero || !GetClientRect(window, out var client) || !ClientToScreen(window, ref origin))
            return false;

        var bounds = Rectangle.FromLTRB(origin.X + client.Left, origin.Y + client.Top,
            origin.X + client.Right, origin.Y + client.Bottom);
        return bounds.Contains(Screen.FromHandle(window).Bounds);
    }

    public static bool WatchKeyboard(IntPtr window) => SetRawKeyboard(window, 0x00000100); // RIDEV_INPUTSINK
    public static void StopWatchingKeyboard() => SetRawKeyboard(IntPtr.Zero, 0x00000001); // RIDEV_REMOVE

    private static bool SetRawKeyboard(IntPtr window, uint flags)
    {
        var device = new RawInputDevice { UsagePage = 1, Usage = 6, Flags = flags, Window = window };
        return RegisterRawInputDevices(ref device, 1, (uint)Marshal.SizeOf<RawInputDevice>());
    }

    public static bool TryReadKeyboard(IntPtr handle, out Keys key, out bool keyDown)
    {
        const ushort Break = 1;
        const ushort Extended = 2;
        uint size = (uint)Marshal.SizeOf<RawKeyboardInput>();
        uint headerSize = (uint)Marshal.SizeOf<RawInputHeader>();
        uint read = GetRawInputData(handle, 0x10000003, out RawKeyboardInput input, ref size, headerSize);
        key = Keys.None;
        keyDown = false;
        if (read == uint.MaxValue || read < headerSize + (uint)Marshal.SizeOf<RawKeyboard>() ||
            input.Header.Type != 1 || input.Data.Keyboard.VirtualKey is 0 or 0xff)
            return false;

        RawKeyboard keyboard = input.Data.Keyboard;
        bool right = (keyboard.Flags & Extended) != 0;
        key = (Keys)keyboard.VirtualKey switch
        {
            Keys.ControlKey => right ? Keys.RControlKey : Keys.LControlKey,
            Keys.Menu => right ? Keys.RMenu : Keys.LMenu,
            Keys mapped => mapped
        };
        keyDown = (keyboard.Flags & Break) == 0;
        return true;
    }

    public static bool Insert(IntPtr target, string text)
    {
        if (target == IntPtr.Zero || GetForegroundWindow() != target || ModifierDown)
            return false;

        var inputs = new Input[text.Length * 2];
        for (int i = 0; i < text.Length; i++)
        {
            inputs[i * 2] = new Input { Type = 1, Data = new InputData { Keyboard = new Keyboard { Scan = text[i], Flags = 4 } } };
            inputs[i * 2 + 1] = inputs[i * 2];
            inputs[i * 2 + 1].Data.Keyboard.Flags |= 2;
        }
        return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>()) == inputs.Length;
    }

    private enum NotificationState
    {
        Busy = 2,
        FullscreenDirect3D = 3
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WindowRect
    {
        public int Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RawInputDevice
    {
        public ushort UsagePage, Usage;
        public uint Flags;
        public IntPtr Window;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RawInputHeader
    {
        public uint Type, Size;
        public IntPtr Device, WParam;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RawKeyboardInput
    {
        public RawInputHeader Header;
        public RawInputData Data;
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    private struct RawInputData
    {
        [FieldOffset(0)] public RawKeyboard Keyboard;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RawKeyboard
    {
        public ushort MakeCode, Flags, Reserved, VirtualKey;
        public uint Message, ExtraInformation;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Input
    {
        public uint Type;
        public InputData Data;
    }

    [StructLayout(LayoutKind.Explicit)]
    private struct InputData
    {
        [FieldOffset(0)] public Keyboard Keyboard;
        [FieldOffset(0)] public Mouse Mouse;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Keyboard
    {
        public ushort VirtualKey, Scan;
        public uint Flags, Time;
        public UIntPtr Extra;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Mouse
    {
        public int X, Y;
        public uint Data, Flags, Time;
        public UIntPtr Extra;
    }

    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr window, out WindowRect rect);
    [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr window, ref Point point);
    [DllImport("shell32.dll")] private static extern int SHQueryUserNotificationState(out NotificationState state);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr window, int id);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] private static extern uint SendInput(uint count, Input[] inputs, int size);
    [DllImport("user32.dll")] private static extern bool RegisterRawInputDevices(ref RawInputDevice devices, uint count, uint size);
    [DllImport("user32.dll")] private static extern uint GetRawInputData(IntPtr handle, uint command, out RawKeyboardInput input, ref uint size, uint headerSize);
}
