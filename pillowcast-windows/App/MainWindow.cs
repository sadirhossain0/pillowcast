using System.Diagnostics;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Graphics;
using Windows.System;
using static Pillowcast.Kit;

namespace Pillowcast;

/// <summary>The one window: signing in, browsing, and the player over them.</summary>
public sealed partial class MainWindow : Window
{
    public AppModel App { get; }
    public Ui Ui { get; }
    public WindowModes Modes { get; }
    public Grid Root { get; } = new();
    private readonly Effect everything;
    private readonly State<string?> notice = new(null);
    private int notices;

    public MainWindow(Updater updater, ISecretStore secrets)
    {
        Title = "Pillowcast";
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "pillowcast.ico"));
        Modes = new(this);
        App = new(secrets, NewEngine, OpenInBrowser);
        Ui = new(App, updater, this);
        App.Notice += Notify;
        updater.Quit = Close;

        Content = Root;
        Root.RequestedTheme = ElementTheme.Dark;
        Root.SizeChanged += (_, _) => Ui.Resized(Root.ActualWidth, Root.ActualHeight);
        // Any movement, click or key counts as someone being awake.
        PointerEventHandler touched = (_, _) => Idle.Note();
        var mouse = new MouseWatch();
        Root.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler((_, e) =>
        {
            if (mouse.Moved(e.GetCurrentPoint(Root).Position)) Idle.Note();
        }), true);
        Root.AddHandler(UIElement.PointerPressedEvent, touched, true);
        Root.AddHandler(UIElement.PointerWheelChangedEvent, touched, true);
        Root.AddHandler(UIElement.KeyDownEvent, new KeyEventHandler((_, _) => Idle.Note()), true);
        Root.KeyDown += (_, e) => e.Handled = e.Handled || BackKey(e.Key);
        Root.PointerPressed += (_, e) =>
        {
            if (App.Player == null && e.GetCurrentPoint(Root).Properties.IsXButton1Pressed) e.Handled = Ui.Back();
        };

        everything = Effect.Root(() => new Effect(Build));
        Closed += (_, _) =>
        {
            App.ClosePlayer();
            everything.Dispose();
            Prefs.Flush();
        };
        WatchForSleep();
    }

    /// <summary>Built again when the look changes.</summary>
    private void Build()
    {
        var look = Look.Current;
        Theme.Show();
        Modes.Colour(look);
        Root.Background = look.Background.Brush();
        Root.Children.Clear();
        var browse = Live(() => App.Phase == Phase.Ready ? new Shell(Ui).View : SignInScreen.Build(Ui));
        // Behind the player, so that every page is still as it was afterwards.
        browse.Bind(b => b.Visibility = Shown(App.Player == null));
        Root.Children.Add(browse);
        Root.Children.Add(Live(() => App.Player is { } player ? new PlayerView(player, Ui, Modes).View : null));
        Root.Children.Add(Live(() => notice.Value is not { } text ? null
            : Box(Label(text, 14).Centered(), look.Surface, 20, 20, 11).With(b =>
            {
                b.At(HorizontalAlignment.Center, VerticalAlignment.Bottom).Margin(20, 0, 20, 32);
                (b.MaxWidth, b.IsHitTestVisible) = (620, false);
                (b.BorderBrush, b.BorderThickness) = (Theme.Hover.Brush(), new(1));
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetLiveSetting(b, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
            })));
    }

    private bool BackKey(VirtualKey key)
    {
        if (App.Player != null || Ui.IsDialogOpen) return false;
        var alt = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        return (key is VirtualKey.Escape or VirtualKey.GoBack || key == VirtualKey.Left && alt) && Ui.Back();
    }

    private async void Notify(string text)
    {
        var mine = ++notices;
        notice.Value = text;
        await Task.Delay(text.Length > 60 ? 6500 : 4000);
        if (mine == notices) notice.Value = null;
    }

    public void ComeToFront()
    {
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } p) p.Restore();
        Activate();
        _ = Native.SetForegroundWindow(Modes.Handle);
    }

    private static void OpenInBrowser(string url)
    {
#if UITEST
        UITest.Opened.Add(url);
#else
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose(); }
        catch (System.ComponentModel.Win32Exception) { }
#endif
    }

    private MpvEngine NewEngine()
    {
        var size = AppWindow.ClientSize;
        return new(Program.DataFolder, ("gpu-context", "d3d11"), ("d3d11-output-mode", "composition"), ("d3d11-composition-size", $"{Math.Max(size.Width, 64)}x{Math.Max(size.Height, 64)}"));
    }

    /// <summary>Time that went by without this being asked means that the computer was asleep.</summary>
    private void WatchForSleep()
    {
        var last = Time.Ticks;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        timer.Tick += (_, _) =>
        {
            var gap = Time.Ticks - last;
            last = Time.Ticks;
            if (gap > 60_000) App.CameBack().Go();
        };
        timer.Start();
        Closed += (_, _) => timer.Stop();
    }
}

/// <summary>
/// How the player's window behaves: full screen, keep on top, and the mini player, a small window in the corner that
/// can be see-through and let clicks pass.
/// </summary>
public sealed class WindowModes : Model
{
    public static readonly double[] Opacities = [1, 0.85, 0.7, 0.55, 0.4];

    private readonly MainWindow window;
    private readonly AppWindow app;
    private RectInt32? before;
    private bool wasFullScreen;
    public nint Handle { get; }

    public bool IsFullScreen { get => Get(field); private set => Set(ref field, value); }
    public bool IsMini { get => Get(field); private set => Set(ref field, value); }
    public bool IsClickThrough { get => Get(field); private set => Set(ref field, value); }
    public static bool KeepOnTop => Prefs.Bool(Prefs.KeepOnTop);
    private static double Opacity => Prefs.Double(Prefs.MiniOpacity);
    /// <summary>Shown over the video.</summary>
    public Action<string> Say = _ => { };

    private double Scale => Math.Max(1, Native.GetDpiForWindow(Handle) / 96.0);
    private int Px(double size) => (int)Math.Round(size * Scale);
    private RectInt32 Screen => DisplayArea.GetFromWindowId(app.Id, DisplayAreaFallback.Nearest).WorkArea;
    private OverlappedPresenter? Frame => app.Presenter as OverlappedPresenter;

    public WindowModes(MainWindow window)
    {
        this.window = window;
        app = window.AppWindow;
        Handle = WinRT.Interop.WindowNative.GetWindowHandle(window);
        Native.DarkTitleBar(Handle);
        Smallest(480, 300);
        var (screen, width, height) = (Screen, Px(1200), Px(760));
        width = Math.Min(width, screen.Width);
        height = Math.Min(height, screen.Height);
        app.MoveAndResize(new(screen.X + (screen.Width - width) / 2, screen.Y + (screen.Height - height) / 2, width, height));
        app.Changed += (_, e) =>
        {
            if (e.DidPresenterChange) IsFullScreen = app.Presenter.Kind == AppWindowPresenterKind.FullScreen;
        };
        // Clicking Pillowcast in the taskbar brings the window to the front: clicks work again.
        window.Activated += async (_, e) =>
        {
            if (!IsClickThrough || e.WindowActivationState == WindowActivationState.Deactivated) return;
            await Task.Delay(600);
            SetClickThrough(false);
        };
    }

    public void Colour(Look look)
    {
        if (!AppWindowTitleBar.IsCustomizationSupported()) return;
        var bar = app.TitleBar;
        bar.BackgroundColor = bar.InactiveBackgroundColor = bar.ButtonBackgroundColor = bar.ButtonInactiveBackgroundColor = look.Bar;
        bar.ForegroundColor = bar.ButtonForegroundColor = bar.ButtonHoverForegroundColor = Theme.White;
        bar.InactiveForegroundColor = bar.ButtonInactiveForegroundColor = Theme.Rgb(0x8A9095);
        bar.ButtonHoverBackgroundColor = look.Surface;
    }

    /// <summary>
    /// After a time without one, Windows draws the title bar over the page instead of above it. Asking for the one and
    /// then the other has it look again.
    /// </summary>
    private void PutTitleBarBack()
    {
        window.ExtendsContentIntoTitleBar = true;
        window.ExtendsContentIntoTitleBar = false;
        if (!AppWindowTitleBar.IsCustomizationSupported()) return;
        app.TitleBar.ResetToDefault();
        Colour(Look.Current);
    }

    private void Smallest(double width, double height)
    {
        if (Frame is not { } frame) return;
        frame.PreferredMinimumWidth = Px(width);
        frame.PreferredMinimumHeight = Px(height);
    }

    private void OnTop(bool on)
    {
        if (Frame is { } frame) frame.IsAlwaysOnTop = on;
    }

    public void EnterPlayer() => OnTop(KeepOnTop);

    /// <summary>Everything goes back to how the browsing screens want it.</summary>
    public void LeavePlayer()
    {
        LeaveMini();
        SetFullScreen(false);
        OnTop(false);
        Say = _ => { };
    }

    // Full screen

    public void ToggleFullScreen()
    {
        if (IsMini) LeaveMini(); else SetFullScreen(!IsFullScreen);
    }

    /// <summary>True when there was something to leave.</summary>
    public bool ExitFullScreen()
    {
        if (!IsMini && !IsFullScreen) return false;
        ToggleFullScreen();
        return true;
    }

    private void SetFullScreen(bool on)
    {
        if (on == IsFullScreen) return;
        app.SetPresenter(on ? AppWindowPresenterKind.FullScreen : AppWindowPresenterKind.Overlapped);
        IsFullScreen = on;
        if (on) return;
        PutTitleBarBack();
        Smallest(480, 300);
        OnTop(window.App.Player != null && KeepOnTop);
    }

    // Keep on top

    public void ToggleKeepOnTop()
    {
        var on = !KeepOnTop;
        Prefs.Set(Prefs.KeepOnTop, on);
        if (!IsMini) OnTop(on);
        Say(on ? "Keep on Top is on" : "Keep on Top is off");
    }

    // Mini player

    public void ToggleMini((int Width, int Height) video)
    {
        if (IsMini) LeaveMini(); else EnterMini(video);
    }

    /// <summary>Shrinks the window into a small player that floats above other windows, in the screen's corner.</summary>
    private void EnterMini((int Width, int Height) video)
    {
        wasFullScreen = IsFullScreen;
        SetFullScreen(false);
        if (Frame is not { } frame) return;
        if (frame.State == OverlappedPresenterState.Maximized) frame.Restore();
        before = new(app.Position.X, app.Position.Y, app.Size.Width, app.Size.Height);
        IsMini = true;
        Smallest(240, 135);
        frame.SetBorderAndTitleBar(true, false);
        frame.IsMaximizable = false;
        frame.IsAlwaysOnTop = true;
        var (screen, width) = (Screen, Px(400));
        var height = (int)Math.Round((double)width * video.Height / Math.Max(1, video.Width));
        app.MoveAndResize(new(screen.X + screen.Width - width - Px(16), screen.Y + screen.Height - height - Px(16), width, height));
        Native.SetSeeThrough(Handle, Opacity, false);
    }

    public void LeaveMini()
    {
        if (!IsMini) return;
        IsClickThrough = false;
        Native.SetSeeThrough(Handle, 1, false);
        if (Frame is { } frame)
        {
            frame.SetBorderAndTitleBar(true, true);
            frame.IsMaximizable = true;
            frame.IsAlwaysOnTop = KeepOnTop;
        }
        PutTitleBarBack();
        if (before is { } b) app.MoveAndResize(b);
        before = null;
        Smallest(480, 300);
        IsMini = false;
        if (wasFullScreen) SetFullScreen(true);
    }

    /// <summary>Lets clicks through to the windows below. Ctrl+Shift+L, or Pillowcast in the taskbar, undoes it.</summary>
    public void SetClickThrough(bool on)
    {
        if (on == IsClickThrough || on && !IsMini) return;
        IsClickThrough = on;
        if (on && Opacity > 0.85) Prefs.Set(Prefs.MiniOpacity, 0.7);
        Native.SetSeeThrough(Handle, Opacity, on);
        if (on) Say("Clicks go through to the windows below. Press Ctrl+Shift+L or click Pillowcast in the taskbar to undo.");
    }

    // Moving the mini player, which has no title bar to hold

    private (Native.Point Cursor, PointInt32 Window)? grabbed;

    public void Grab() => grabbed = Native.GetCursorPos(out var at) == 0 ? null : (at, app.Position);
    public void LetGo() => grabbed = null;
    /// <summary>True once it has moved, so that letting go isn't a click.</summary>
    public bool Drag()
    {
        if (grabbed is not { } from || Native.GetCursorPos(out var at) == 0) return false;
        var (x, y) = (at.X - from.Cursor.X, at.Y - from.Cursor.Y);
        if (Math.Abs(x) + Math.Abs(y) < 6) return false;
        app.Move(new(from.Window.X + x, from.Window.Y + y));
        return true;
    }
}
