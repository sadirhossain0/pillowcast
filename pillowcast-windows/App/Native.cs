using System.Runtime.InteropServices;
using Microsoft.UI.Input;
using WinRT;

namespace Pillowcast;

/// <summary>What Windows only offers through its older interfaces.</summary>
internal static unsafe partial class Native
{
    [StructLayout(LayoutKind.Sequential)]
    private struct LastInput { public uint Size, Time; }
    [StructLayout(LayoutKind.Sequential)]
    public struct Point { public int X, Y; }

    [LibraryImport("user32.dll")] private static partial int GetLastInputInfo(ref LastInput info);
    [LibraryImport("kernel32.dll")] private static partial uint GetTickCount();
    [LibraryImport("kernel32.dll")] private static partial uint SetThreadExecutionState(uint flags);
    [LibraryImport("user32.dll", EntryPoint = "PostMessageW")] private static partial int PostMessage(nint window, uint message, nint w, nint l);
    [LibraryImport("powrprof.dll")] private static partial byte SetSuspendState(byte hibernate, byte force, byte noWake);
    [LibraryImport("user32.dll")] public static partial uint GetDpiForWindow(nint window);
    [LibraryImport("user32.dll")] public static partial int GetCursorPos(out Point point);
    [LibraryImport("user32.dll")] private static partial int SetCursorPos(int x, int y);
    [LibraryImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] private static partial nint GetWindowLong(nint window, int index);
    [LibraryImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] private static partial nint SetWindowLong(nint window, int index, nint value);
    [LibraryImport("user32.dll")] private static partial int SetLayeredWindowAttributes(nint window, uint colour, byte alpha, uint flags);
    [LibraryImport("user32.dll")] public static partial int SetForegroundWindow(nint window);
    [LibraryImport("user32.dll")] public static partial int AllowSetForegroundWindow(int process);
    [LibraryImport("dwmapi.dll")] private static partial int DwmSetWindowAttribute(nint window, uint attribute, ref int value, int size);

    /// <summary>Seconds since the last key or mouse movement anywhere on the computer.</summary>
    public static double? IdleSeconds()
    {
        var info = new LastInput { Size = (uint)sizeof(LastInput) };
        // Both count milliseconds since the computer started, and start over after 49 days.
        return GetLastInputInfo(ref info) == 0 ? null : unchecked(GetTickCount() - info.Time) / 1000.0;
    }

    /// <summary>Continuous, system required, display required.</summary>
    public static void KeepAwake(bool on) => SetThreadExecutionState(on ? 0x80000003 : 0x80000000);
    /// <summary>Broadcasts "turn the monitor off", as a screen saver does.</summary>
    public static void TurnOffDisplay() => PostMessage(0xFFFF, 0x0112, 0xF170, 2);
    public static void Sleep() => Task.Run(() => SetSuspendState(0, 0, 0));

    [LibraryImport("user32.dll")] private static partial nint CreateCursor(nint app, int x, int y, int width, int height, byte* and, byte* xor);

    /// <summary>A pointer with nothing in it: WinUI has no "none".</summary>
    public static readonly InputCursor NoPointer = MakeNoPointer();

    private static InputCursor MakeNoPointer()
    {
        const int size = 32;
        byte* keep = stackalloc byte[size * size / 8], flip = stackalloc byte[size * size / 8];
        new Span<byte>(keep, size * size / 8).Fill(0xFF);
        new Span<byte>(flip, size * size / 8).Clear();
        var empty = CreateCursor(0, 0, 0, size, size, keep, flip);
        // IInputCursorStaticsInterop.CreateFromHCursor, the first after IInspectable's six.
        using var statics = WinRT.ActivationFactory.Get("Microsoft.UI.Input.InputCursor", new Guid("ac6f5065-90c4-46ce-beb7-05e138e54117"));
        nint made = 0;
        Marshal.ThrowExceptionForHR(((delegate* unmanaged[Stdcall]<nint, nint, nint*, int>)(*(void***)statics.ThisPtr)[6])(statics.ThisPtr, empty, &made));
        try { return InputCursor.FromAbi(made); }
        finally { Marshal.Release(made); }
    }

    /// <summary>Moves the mouse by one pixel: only then does Windows look again at which pointer to show.</summary>
    public static void RefreshPointer()
    {
        nudge = -nudge;
        if (GetCursorPos(out var at) != 0) SetCursorPos(at.X + nudge, at.Y);
    }

    private static int nudge = 1;

    public static void DarkTitleBar(nint window)
    {
        var on = 1;
        _ = DwmSetWindowAttribute(window, 20, ref on, sizeof(int));
    }

    /// <summary>How solid a window is, and whether clicks go to the windows below it.</summary>
    public static void SetSeeThrough(nint window, double opacity, bool clickThrough)
    {
        const int exStyle = -20, layered = 0x80000, transparent = 0x20;
        var style = GetWindowLong(window, exStyle) & ~(layered | transparent);
        if (opacity < 1 || clickThrough) style |= layered;
        if (clickThrough) style |= transparent;
        SetWindowLong(window, exStyle, style);
        if ((style & layered) != 0) SetLayeredWindowAttributes(window, 0, (byte)Math.Round(Math.Clamp(opacity, 0.1, 1) * 255), 2);
    }

    // The video

    [StructLayout(LayoutKind.Sequential)]
    private struct Matrix { public float M11, M12, M21, M22, X, Y; }

    private static nint Query(nint from, string id)
    {
        if (from == 0) return 0;
        var guid = new Guid(id);
        return Marshal.QueryInterface(from, in guid, out var found) >= 0 ? found : 0;
    }

    /// <summary>Puts mpv's picture in the panel, or takes it out (0). The panel keeps its own hold on it.</summary>
    public static void ShowSwapChain(Microsoft.UI.Xaml.Controls.SwapChainPanel panel, nint swapChain)
    {
        // ISwapChainPanelNative
        var native = Query(((IWinRTObject)panel).NativeObject.ThisPtr, "63aad0b8-7c24-40ff-85a8-640d944cc325");
        if (native == 0) return;
        ((delegate* unmanaged[Stdcall]<nint, nint, int>)(*(void***)native)[3])(native, swapChain);
        Marshal.Release(native);
    }

    /// <summary>The picture is made in real pixels, and the panel measures in scaled ones.</summary>
    public static void ScaleSwapChain(nint swapChain, float scaleX, float scaleY)
    {
        // IDXGISwapChain2.SetMatrixTransform
        var chain = Query(swapChain, "a8be2ac4-199f-4946-b331-79599fb98de7");
        if (chain == 0) return;
        var matrix = new Matrix { M11 = 1 / scaleX, M22 = 1 / scaleY };
        ((delegate* unmanaged[Stdcall]<nint, Matrix*, int>)(*(void***)chain)[34])(chain, &matrix);
        Marshal.Release(chain);
    }
}
