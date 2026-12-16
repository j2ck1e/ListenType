using System.Runtime.InteropServices;

namespace ListenType;

internal static class Native
{
    public const int HotKeyMessage = 0x0312;
    private const uint NoRepeat = 0x4000;

    public static bool Register(IntPtr window, Keys key) => RegisterHotKey(window, 1, NoRepeat, (uint)key);
    public static void Unregister(IntPtr window) => UnregisterHotKey(window, 1);
    public static bool IsDown(Keys key) => GetAsyncKeyState((int)key) < 0;

    public static bool Insert(IntPtr target, string text)
    {
        if (target == IntPtr.Zero || GetForegroundWindow() != target ||
            IsDown(Keys.ControlKey) || IsDown(Keys.Menu) || IsDown(Keys.ShiftKey) ||
            IsDown(Keys.LWin) || IsDown(Keys.RWin))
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
    [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr window, int id);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] private static extern uint SendInput(uint count, Input[] inputs, int size);
}
