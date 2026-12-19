using System.Diagnostics;
using System.Runtime.InteropServices;

namespace CleanAnalog.Platform.ScreenCleaning;

/// <summary>
/// Swallows keyboard (and optionally mouse) input for Screen Cleaning with WH_KEYBOARD_LL / WH_MOUSE_LL.
/// Needs no admin rights and must be installed on a thread with a message loop (the UI thread).
/// Ctrl+Alt+Del and Win+L cannot be blocked, which is the guaranteed way out; Windows also removes
/// the hook by itself if the app stops answering (LowLevelHooksTimeout).
/// </summary>
public sealed class LowLevelInputBlocker : IDisposable
{
    const int WH_KEYBOARD_LL = 13, WH_MOUSE_LL = 14;
    const int WM_KEYDOWN = 0x0100, WM_KEYUP = 0x0101, WM_SYSKEYDOWN = 0x0104, WM_SYSKEYUP = 0x0105;

    delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

    readonly HookProc _keyboardProc, _mouseProc; // kept alive while hooked
    IntPtr _keyboardHook, _mouseHook;

    /// <summary>Virtual-key code and whether it went down. Raised for every swallowed key.</summary>
    public event Action<int, bool>? Key;

    public LowLevelInputBlocker()
    {
        _keyboardProc = KeyboardProc;
        _mouseProc = MouseProc;
    }

    public bool KeyboardLocked => _keyboardHook != IntPtr.Zero;
    public bool MouseLocked => _mouseHook != IntPtr.Zero;

    /// <summary>Installs the hooks. Returns false if the keyboard hook could not be set.</summary>
    public bool Install(bool lockMouse)
    {
        Uninstall();
        var module = GetModuleHandle(Process.GetCurrentProcess().MainModule?.ModuleName);
        _keyboardHook = SetWindowsHookEx(WH_KEYBOARD_LL, _keyboardProc, module, 0);
        if (_keyboardHook == IntPtr.Zero) return false;
        if (lockMouse) _mouseHook = SetWindowsHookEx(WH_MOUSE_LL, _mouseProc, module, 0);
        return true;
    }

    public void Uninstall()
    {
        if (_keyboardHook != IntPtr.Zero) { UnhookWindowsHookEx(_keyboardHook); _keyboardHook = IntPtr.Zero; }
        if (_mouseHook != IntPtr.Zero) { UnhookWindowsHookEx(_mouseHook); _mouseHook = IntPtr.Zero; }
    }

    IntPtr KeyboardProc(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode < 0) return CallNextHookEx(IntPtr.Zero, nCode, wParam, lParam);
        int vk = Marshal.ReadInt32(lParam);
        int msg = (int)wParam;
        try
        {
            if (msg is WM_KEYDOWN or WM_SYSKEYDOWN) Key?.Invoke(vk, true);
            else if (msg is WM_KEYUP or WM_SYSKEYUP) Key?.Invoke(vk, false);
        }
        catch { }
        return 1; // swallow
    }

    IntPtr MouseProc(int nCode, IntPtr wParam, IntPtr lParam) =>
        nCode < 0 ? CallNextHookEx(IntPtr.Zero, nCode, wParam, lParam) : 1;

    public void Dispose() => Uninstall();

    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll")]
    static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr GetModuleHandle(string? lpModuleName);
}
