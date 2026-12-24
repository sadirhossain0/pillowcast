using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;
using Windows.System;
using Windows.UI.Core;
using static Pillowcast.Kit;

namespace Pillowcast;

/// <summary>The video, with Pillowcast's own controls over it.</summary>
public sealed class PlayerView
{
    private enum Panel { Sleep, Tracks, Speed, More, Keys }

    private readonly PlayerController c;
    private readonly Ui ui;
    private readonly WindowModes modes;
    private readonly State<bool> controlsWanted = new(true);
    private readonly State<Panel?> panel = new(null);
    private readonly DispatcherTimer hiding = new() { Interval = TimeSpan.FromSeconds(3) };
    private readonly Stage root = new() { Background = Theme.Black.Brush(), IsTabStop = true, UseSystemFocusVisuals = false };
    public UIElement View => root;

    /// <summary>The controls also show whenever playback has stopped, so it's clear what happened.</summary>
    private bool ShowsControls => (controlsWanted.Value || !c.IsPlaying && !c.IsBuffering) && panel.Value == null;

    public PlayerView(PlayerController c, Ui ui, WindowModes modes)
    {
        (this.c, this.ui, this.modes) = (c, ui, modes);
        root.Named("Player");
        hiding.Tick += (_, _) =>
        {
            if (c.IsScrubbing || VolumeHeld) return;
            hiding.Stop();
            if (c.IsPlaying && panel.Value == null) controlsWanted.Value = false;
        };
        When(() => (_, _) = (c.IsPlaying, panel.Value), Show);

        root.Children.Add(Video());
        root.Children.Add(new Border { Background = Theme.Black.Brush(), OpacityTransition = new() { Duration = TimeSpan.FromMilliseconds(600) }, IsHitTestVisible = false }.Bind(b => b.Opacity = c.IsScreenDimmed ? 1 : 0));
        root.Children.Add(Surface());
        root.Children.Add(Live(() => c.IsBuffering && c.ErrorMessage == null ? Ring(44).Middle() : null).With(g => g.IsHitTestVisible = false));
        root.Children.Add(Live(() => modes.IsMini ? MiniControls() : Controls()).With(g => g.OpacityTransition = new() { Duration = TimeSpan.FromMilliseconds(200) }).Bind(g =>
        {
            g.Opacity = ShowsControls ? 1 : 0;
            g.IsHitTestVisible = ShowsControls;
        }));
        root.Children.Add(Live(SkipButton));
        root.Children.Add(Live(UpNext));
        root.Children.Add(Live(() => c.StillWatchingLeft != null ? StillWatching() : c.SleepTimer.IsFading ? FadingBanner() : null));
        root.Children.Add(Live(() => c.ErrorMessage != null ? ErrorCard() : c.PausedBySleepTimer && panel.Value == null && !modes.IsMini ? SleptCard() : null));
        root.Children.Add(Live(() => panel.Value is { } open ? SidePanel(open) : null));
        root.Children.Add(Live(() => c.Toast is not { } text ? null
            : Box(Label(text, modes.IsMini ? 12 : 14).Centered(), Look.Current.Surface.Fade(0.95), 20, 18, 9).With(b => (b.MaxWidth, b.IsHitTestVisible) = (520, false))
                .At(HorizontalAlignment.Center, VerticalAlignment.Top).Margin(16, modes.IsMini ? 34 : 76, 16, 0)));

        root.PointerMoved += (_, e) =>
        {
            if (mouse.Moved(e.GetCurrentPoint(root).Position)) Show();
        };
        root.PreviewKeyDown += (_, e) => e.Handled = Key(e.Key);
        root.CharacterReceived += (_, e) => e.Handled = Character(e.Character);
        root.Loaded += (_, _) => TakeFocus();
        // The shortcuts need the keyboard to be somewhere in here.
        root.LosingFocus += (_, e) =>
        {
            if (e.NewFocusedElement == null || e.NewFocusedElement is ScrollViewer s && !IsInside(s)) e.TrySetNewFocusedElement(root);
        };
        new Effect(() => root.HidesPointer(!ShowsControls && panel.Value == null && !modes.IsMini && c.ErrorMessage == null && c.StillWatchingLeft == null));
        // The subtitles move up to make room.
        new Effect(() => (c.Engine as MpvEngine)?.Set("sub-pos", ShowsControls && !modes.IsMini ? "86" : "100"));

        modes.Say = c.Flash;
        modes.EnterPlayer();
        Effect.OnCleanup(() =>
        {
            hiding.Stop();
            Effect.Untracked(modes.LeavePlayer);
        });
    }

    private bool IsInside(DependencyObject? element)
    {
        while (element != null && element != root) element = VisualTreeHelper.GetParent(element);
        return element != null;
    }

    private void TakeFocus() => root.Focus(FocusState.Programmatic);

    private void Show()
    {
        controlsWanted.Value = true;
        hiding.Stop();
        hiding.Start();
    }

    // The picture

    private SwapChainPanel Video()
    {
        var screen = new SwapChainPanel();
        if (c.Engine is not MpvEngine engine) return screen;
        void Resize()
        {
            if (screen.ActualWidth < 1 || screen.ActualHeight < 1) return;
            engine.SetPictureSize((int)Math.Round(screen.ActualWidth * screen.CompositionScaleX), (int)Math.Round(screen.ActualHeight * screen.CompositionScaleY));
            Native.ScaleSwapChain(engine.SwapChain, screen.CompositionScaleX, screen.CompositionScaleY);
        }
        void Changed(nint chain)
        {
            Native.ShowSwapChain(screen, chain);
            Resize();
        }
        screen.SizeChanged += (_, _) => Resize();
        screen.CompositionScaleChanged += (_, _) => Resize();
        engine.SwapChainChanged += Changed;
        if (engine.SwapChain != 0) Changed(engine.SwapChain);
        Effect.OnCleanup(() => engine.SwapChainChanged -= Changed);
        return screen;
    }

    private readonly MouseWatch mouse = new();
    private long lastClick;
    private bool clickToggled;

    /// <summary>
    /// Clicks on the picture. A double click is spotted here, so that a single one never has to wait to see whether a
    /// second follows.
    /// </summary>
    private Grid Surface()
    {
        var surface = new Grid { Background = Theme.Clear.Brush() }.Named("Video");
        var pressed = false;
        var moved = false;
        surface.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(surface).Properties.IsLeftButtonPressed) return;
            // Otherwise Windows gives the keyboard to whatever is behind this, and the shortcuts stop.
            e.Handled = true;
            (pressed, moved) = (surface.CapturePointer(e.Pointer), false);
            if (modes.IsMini) modes.Grab();
        };
        surface.PointerMoved += (_, _) =>
        {
            if (pressed && modes.IsMini && modes.Drag()) moved = true;
        };
        surface.PointerReleased += (_, e) =>
        {
            e.Handled = true;
            surface.ReleasePointerCapture(e.Pointer);
            modes.LetGo();
            if (pressed && !moved) Clicked();
            pressed = false;
        };
        surface.PointerCaptureLost += (_, _) => modes.LetGo();
        return surface;
    }

    private void Clicked()
    {
        c.NoteActivity();
        TakeFocus();
        if (panel.Value != null)
        {
            panel.Value = null;
            return;
        }
        var now = Time.Ticks;
        if (now - lastClick < 450)
        {
            lastClick = 0;
            // The first click paused or played: put that back.
            if (clickToggled) c.TogglePlayPause();
            modes.ToggleFullScreen();
            return;
        }
        lastClick = now;
        clickToggled = ShowsControls;
        if (clickToggled) c.TogglePlayPause();
        Show();
    }

    // Keys

    private static bool Down(VirtualKey key) => Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private bool Done(Action action)
    {
        action();
        Show();
        return true;
    }

    private void Close() => ui.App.ClosePlayer();
    private void Open(Panel? which) => panel.Value = which;

    private bool Key(VirtualKey key)
    {
        c.NoteActivity();
        var (ctrl, shift, alt) = (Down(VirtualKey.Control), Down(VirtualKey.Shift), Down(VirtualKey.Menu));
        // Media keys, which have no names here.
        switch ((int)key)
        {
            case 0xB3: return Done(c.TogglePlayPause);
            case 0xB2: return Done(c.Pause);
            case 0xB0: return Done(c.PlayNext);
        }
        if (key == VirtualKey.Escape && panel.Value != null)
        {
            Open(null);
            TakeFocus();
            return true;
        }
        if (ctrl && shift)
        {
            switch (key)
            {
                case VirtualKey.M: return Done(() => modes.ToggleMini(c.VideoSize));
                case VirtualKey.T: return Done(modes.ToggleKeepOnTop);
                case VirtualKey.L: return Done(() => modes.SetClickThrough(!modes.IsClickThrough));
                case VirtualKey.P: return Done(c.TogglePrivate);
                default: return false;
            }
        }
        if (panel.Value != null) return false;
        if (ctrl) return key == VirtualKey.Right && Done(c.PlayNext);
        if (alt) return key is VirtualKey.Left && Done(Close);
        // Somebody going through the buttons with Tab presses and moves them with these.
        if (FocusManager.GetFocusedElement(root.XamlRoot) is Control { FocusState: FocusState.Keyboard } focused && focused != root)
        {
            if (key == VirtualKey.Space && focused is ButtonBase) return false;
            if (focused is Slider && key is VirtualKey.Left or VirtualKey.Right or VirtualKey.Up or VirtualKey.Down) return false;
        }
        switch (key)
        {
            case VirtualKey.Space or VirtualKey.K: return Done(c.TogglePlayPause);
            case VirtualKey.Left or VirtualKey.J: return Done(() => c.Skip(-10));
            case VirtualKey.Right or VirtualKey.L: return Done(() => c.Skip(30));
            case VirtualKey.Up: return Done(() => c.ChangeVolume(0.1));
            case VirtualKey.Down: return Done(() => c.ChangeVolume(-0.1));
            case VirtualKey.M: return Done(c.ToggleMute);
            case VirtualKey.F: return Done(modes.ToggleFullScreen);
            case VirtualKey.S: return Done(c.SkipMarker);
            case VirtualKey.N: return Done(c.PlayNext);
            case VirtualKey.T: return Done(() => Open(Panel.Sleep));
            case VirtualKey.D: return Done(c.ToggleScreenDimmed);
            case VirtualKey.Z: return Done(c.Snooze);
            case VirtualKey.Escape:
                if (!modes.ExitFullScreen()) Close();
                return true;
            case VirtualKey.GoBack: return Done(Close);
            default:
                Show();
                return false;
        }
    }

    /// <summary>The ones that are in other places on other keyboards.</summary>
    private bool Character(char typed)
    {
        if (panel.Value != null) return false;
        return typed switch
        {
            '?' => Done(() => Open(Panel.Keys)),
            ']' => Done(() => c.ChangeSpeed(1)),
            '[' => Done(() => c.ChangeSpeed(-1)),
            '\\' => Done(() => c.ChooseSpeed(1)),
            _ => false,
        };
    }

    // Controls

    private Button Act(string name, string icon, Action action, double size = 19) => IconButton(name, icon, () =>
    {
        c.NoteActivity();
        action();
        Show();
    }, size);

    private Button PlayPause(double size) => Act("Play", Icons.Play, c.TogglePlayPause, size).Bind(b =>
    {
        ((FontIcon)b.Content).Glyph = c.IsPlaying ? Icons.Pause : Icons.Play;
        b.Named(c.IsPlaying ? "Pause" : "Play");
        ToolTipService.SetToolTip(b, c.IsPlaying ? "Pause (Space)" : "Play (Space)");
    });

    private static Button Hint(Button button, string keys)
    {
        ToolTipService.SetToolTip(button, $"{AutomationProperties.GetName(button)} ({keys})");
        return button;
    }

    private static Border Badge(string icon, string text) => Box(Row(7, Icon(icon, 13, Look.Current.Accent), Label(text, 13, lines: 1)), Theme.Argb(0x33FFFFFF), 14, 11, 5);

    private Grid Controls()
    {
        var timer = c.SleepTimer;
        var accent = Look.Current.Accent;
        var titles = Column(0, Label("", 18, weight: Theme.Bold, lines: 1).Bind(t => t.Text = c.Title), Label("", 14, Theme.Subtle, lines: 1).Bind(t => (t.Text, t.Visibility) = (c.Subtitle, Shown(c.Subtitle.Length > 0))));
        titles.VerticalAlignment = VerticalAlignment.Center;
        var badges = Live(() => Row(8,
            c.IsSleepMix ? Badge(c.MixLabel == "Shuffle" ? Icons.Shuffle : Icons.Moon, c.MixLabel) : null,
            c.IsPrivate && !(ui.IsNarrow && c.IsSleepMix) ? Badge(Icons.Hidden, "Private") : null,
            timer.IsActive ? Press(Badge(Icons.Moon, timer.Mode == SleepMode.Countdown || ui.IsNarrow ? timer.ShortLabel : timer.EndOfItemLabel), "Sleep timer", () => Open(Panel.Sleep), 14) : null));
        var top = Columns(10, (IconButton("Back", Icons.Back, Close), 0), (titles, 1), (badges, 0));
        (top.Padding, top.VerticalAlignment) = (new(10, 10, 18, 0), VerticalAlignment.Top);

        var buttons = Columns(0,
            (PlayPause(24), 0),
            (Hint(Act("Back 10 seconds", Icons.Back10, () => c.Skip(-10)), "←"), 0),
            (Hint(Act("Forward 30 seconds", Icons.Forward30, () => c.Skip(30)), "→"), 0),
            (Live(() => c.NextItem == null ? null : Hint(Act("Next episode", Icons.Next, c.PlayNext), "N")), 0),
            (Label("", 14, lines: 1).Margin(10, 0, 10, 0).With(t => (t.VerticalAlignment, t.Named("Time").FontFamily) = (VerticalAlignment.Center, FontFamily.XamlAutoFontFamily)).Bind(t => t.Text = $"{Text.Time(c.CurrentTime)} / {Text.Time(c.Duration)}"), 1),
            (Live(() => ui.IsNarrow ? null : Volume()), 0),
            (Live(() => ui.IsNarrow ? null : c.Speed == 1 ? IconButton("Speed", Icons.Speed, () => Open(Panel.Speed), 19)
                : Press(Label(SpeedLabel(c.Speed), 15, accent, Theme.Bold).Middle(), "Speed", () => Open(Panel.Speed), 22, hover: Theme.Hover.Brush()).Size(56, 43)), 0),
            (IconButton("Audio and subtitles", Icons.Captions, () => Open(Panel.Tracks), 19), 0),
            (Live(() => Hint(IconButton("Sleep timer", Icons.Moon, () => Open(Panel.Sleep), 19, timer.IsActive ? accent : null), "T")), 0),
            (Live(() => c.IsScreenDimmed ? Act("Bring the picture back", Icons.Sun, c.ToggleScreenDimmed) : null), 0),
            (Hint(IconButton("Mini player", Icons.Mini, () => modes.ToggleMini(c.VideoSize), 19), "Ctrl+Shift+M"), 0),
            (IconButton("More", Icons.More, () => Open(Panel.More), 19), 0),
            (Live(() => Hint(IconButton(modes.IsFullScreen ? "Leave full screen" : "Full screen", modes.IsFullScreen ? Icons.ExitFullScreen : Icons.FullScreen, modes.ToggleFullScreen, 19), "F")), 0));
        buttons.Padding = new(12, 0, 12, 10);
        var bottom = Column(0, Scrubber(), buttons);
        bottom.VerticalAlignment = VerticalAlignment.Bottom;
        return Layers(
            new Border { Background = Theme.Gradient(false, (0, Theme.Argb(0xB3000000)), (0.24, Theme.Argb(0)), (0.6, Theme.Argb(0)), (1, Theme.Argb(0xD9000000))), IsHitTestVisible = false },
            top, bottom);
    }

    private static string SpeedLabel(double speed) => $"{speed.ToString("0.##", System.Globalization.CultureInfo.InvariantCulture)}×";

    private bool VolumeHeld;

    private StackPanel Volume()
    {
        var slider = new Slider { Minimum = 0, Maximum = 100, Width = 100, Margin = new(2, 0, 10, 0), IsThumbToolTipEnabled = false, StepFrequency = 1, SmallChange = 5 }.Named("Volume");
        slider.Bind(s => s.Value = c.IsMuted ? 0 : c.Volume * 100);
        slider.ValueChanged += (_, e) =>
        {
            if (Math.Abs(e.NewValue - (c.IsMuted ? 0 : c.Volume * 100)) > 0.6) c.SetVolume(e.NewValue / 100);
            Show();
        };
        slider.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => VolumeHeld = true), true);
        slider.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => VolumeHeld = false), true);
        slider.PointerCaptureLost += (_, _) => VolumeHeld = false;
        return Row(0, Hint(Act("Mute", Icons.Volume, c.ToggleMute).Bind(b => ((FontIcon)b.Content).Glyph = c.IsMuted || c.Volume == 0 ? Icons.Mute : c.Volume < 0.5 ? Icons.VolumeLow : Icons.Volume), "M"), slider);
    }

    /// <summary>The mini player: just enough to play, pause and go back to the full window.</summary>
    private Grid MiniControls() => Layers(
        new Border { Background = Theme.Argb(0x66000000).Brush(), IsHitTestVisible = false },
        Row(2, Act("Back 10 seconds", Icons.Back10, () => c.Skip(-10)), PlayPause(26), Act("Forward 30 seconds", Icons.Forward30, () => c.Skip(30))).Middle(),
        Row(0, Hint(IconButton("Click-through", Icons.ClickThrough, () => modes.SetClickThrough(true), 14), "Ctrl+Shift+L"), IconButton("Back to the full player", Icons.Expand, modes.LeaveMini, 14))
            .At(HorizontalAlignment.Right, VerticalAlignment.Top).Margin(2, 2, 2, 2),
        Live(() => ProgressLine(c.Duration > 0 ? Math.Clamp(c.CurrentTime / c.Duration, 0, 1) : 0, 3)).With(g => g.VerticalAlignment = VerticalAlignment.Bottom),
        Live(() => c.SleepTimer.IsActive ? Label($"☾ {c.SleepTimer.ShortLabel}", 12, Look.Current.Accent).At(HorizontalAlignment.Left, VerticalAlignment.Top).Margin(9, 8, 0, 0) : null).With(g => g.IsHitTestVisible = false));

    // The timeline

    /// <summary>With the server's preview pictures above it, where the mouse is or while dragging.</summary>
    private Grid Scrubber()
    {
        var look = Look.Current;
        var dragging = new State<double?>(null);
        var pointing = new State<double?>(null);
        double Total() => Math.Max(1, c.Duration);
        double Fraction() => dragging.Value ?? Math.Clamp(c.CurrentTime / Total(), 0, 1);
        var line = new Canvas { Height = 34, Background = Theme.Clear.Brush() };
        var width = new State<double>(0);
        line.SizeChanged += (_, e) => width.Value = e.NewSize.Width;

        Border Bar(Windows.UI.Color color) => new() { Background = color.Brush(), IsHitTestVisible = false };
        double Thick() => dragging.Value != null || pointing.Value != null ? 7 : 4;
        void Put(Border bar, double from, double to)
        {
            Canvas.SetLeft(bar, from * width.Value);
            Canvas.SetTop(bar, 17 - Thick() / 2);
            (bar.Width, bar.Height, bar.CornerRadius) = (Math.Max(0, (to - from) * width.Value), Thick(), new(Thick() / 2));
        }
        line.Children.Add(Bar(Theme.Argb(0x40FFFFFF)).Bind(b => Put(b, 0, 1)));
        // Where the intro and credits are.
        var markers = new Canvas { IsHitTestVisible = false };
        new Effect(() =>
        {
            markers.Children.Clear();
            foreach (var m in c.Item?.Markers ?? [])
                markers.Children.Add(Bar(look.Glow.Fade(0.45)).Bind(b => Put(b, Math.Clamp(m.Start / Total(), 0, 1), Math.Clamp(m.End / Total(), 0, 1))));
        });
        line.Children.Add(markers);
        line.Children.Add(Bar(look.Accent).Bind(b => Put(b, 0, Fraction())));
        line.Children.Add(Bar(Theme.White).Bind(b =>
        {
            var size = Thick() > 4 ? 18 : 13;
            (b.Width, b.Height, b.CornerRadius) = (size, size, new(size / 2.0));
            Canvas.SetLeft(b, Fraction() * width.Value - size / 2.0);
            Canvas.SetTop(b, 17 - size / 2.0);
        }));

        double At(PointerRoutedEventArgs e) => Math.Clamp(e.GetCurrentPoint(line).Position.X / Math.Max(1, line.ActualWidth), 0, 1);
        void Finish(bool go)
        {
            if (dragging.Value is { } to && go) c.Seek(to * Total());
            dragging.Value = null;
            c.IsScrubbing = false;
            Show();
        }
        line.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(line).Properties.IsLeftButtonPressed || !line.CapturePointer(e.Pointer)) return;
            e.Handled = true;
            c.NoteActivity();
            c.IsScrubbing = true;
            dragging.Value = At(e);
        };
        line.PointerMoved += (_, e) =>
        {
            pointing.Value = At(e);
            if (dragging.Value != null) dragging.Value = At(e);
        };
        line.PointerReleased += (_, e) =>
        {
            Finish(true);
            line.ReleasePointerCapture(e.Pointer);
        };
        line.PointerExited += (_, _) => pointing.Value = null;
        line.PointerCaptureLost += (_, _) =>
        {
            if (dragging.Value != null) Finish(false);
            pointing.Value = null;
        };
        Effect.OnCleanup(() => c.IsScrubbing = false);

        var preview = Live(() => (dragging.Value ?? pointing.Value) is { } at && c.Duration > 0 ? Preview(at, width.Value) : null);
        (preview.IsHitTestVisible, preview.VerticalAlignment) = (false, VerticalAlignment.Bottom);
        var timeline = new TimelineBar(c) { HorizontalContentAlignment = HorizontalAlignment.Stretch, IsTabStop = false, HorizontalAlignment = HorizontalAlignment.Stretch, Content = Layers(preview.Margin(0, 0, 0, 34), line.With(l => l.VerticalAlignment = VerticalAlignment.Bottom)) }.Named("Timeline");
        return Layers(timeline).With(g => g.Margin = new(22, 0, 22, 0));
    }

    private readonly Dictionary<int, BitmapImage> frames = [];
    private PreviewThumbnails? framesOf;

    private FrameworkElement Preview(double at, double width)
    {
        const double card = 200;
        var seconds = at * c.Duration;
        BitmapImage? picture = null;
        if (c.Previews is { } previews)
        {
            if (previews != framesOf) frames.Clear();
            framesOf = previews;
            var index = previews.IndexAt(seconds);
            if (!frames.TryGetValue(index, out picture))
            {
                frames[index] = picture = new BitmapImage { DecodePixelWidth = 320 };
                Decode(picture, previews.Jpeg(index)).Go();
            }
        }
        var content = Column(5,
            picture == null ? null : new Border { Width = card, Height = card * 9 / 16, CornerRadius = new(8), BorderBrush = Theme.Argb(0x3DFFFFFF).Brush(), BorderThickness = new(1), Background = new ImageBrush { ImageSource = picture, Stretch = Stretch.UniformToFill } },
            Box(Label(Text.Time(seconds), 13), Theme.Argb(0xCC000000), 6, 9, 3).With(b => b.HorizontalAlignment = HorizontalAlignment.Center));
        (content.Width, content.HorizontalAlignment) = (card, HorizontalAlignment.Left);
        return content.Margin(Math.Clamp(at * width - card / 2, 0, Math.Max(0, width - card)), 0, 0, 0);
    }

    private static async Task Decode(BitmapImage image, byte[] jpeg)
    {
        using var stream = new InMemoryRandomAccessStream();
        await stream.WriteAsync(System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.AsBuffer(jpeg));
        stream.Seek(0);
        // A damaged picture just isn't shown.
        try { await image.SetSourceAsync(stream); }
        catch (Exception e) when (e is System.Runtime.InteropServices.COMException or ArgumentException) { }
    }

    // Cards over the video

    private static Border Card(double width, params ReadOnlySpan<UIElement?> children)
    {
        var card = Box(Column(12, children), Look.Current.Surface.Fade(0.97), 18, 24, 20);
        (card.Width, card.BorderBrush, card.BorderThickness) = (width, Theme.Hover.Brush(), new(1));
        return card;
    }

    private static Flow CenterButtons(params ReadOnlySpan<UIElement?> buttons) => Wrap(10, buttons).With(f => f.HorizontalAlignment = HorizontalAlignment.Center);
    private static FontIcon CardIcon(string icon, Windows.UI.Color? color = null) => Icon(icon, 34, color ?? Look.Current.Accent).With(i => i.HorizontalAlignment = HorizontalAlignment.Center);

    private Button? SkipButton() => modes.IsMini || panel.Value != null || c.SkipMarkerLabel is not { } label ? null
        : Secondary(label, Icons.Next, c.SkipMarker, Theme.Argb(0xE6303030)).At(HorizontalAlignment.Right, VerticalAlignment.Bottom).Bind(b => b.Margin = new(0, 0, 30, ShowsControls ? 120 : 44));

    private Border? UpNext()
    {
        if (modes.IsMini || panel.Value != null || c.UpNextSecondsLeft == null || c.NextItem is not { } next) return null;
        return Card(370,
            Label("", 14, Look.Current.Accent, Theme.Bold).Bind(t => t.Text = $"Up next in {c.UpNextSecondsLeft}"),
            Columns(12,
                (Picture(ui.App.ServerFor(next)?.ImageURL(next.LandscapePath, 240, 136), 6).Size(120, 67.5), 0),
                (Column(2, Label(next.CardTitle, 14, weight: Theme.Bold, lines: 1), Label(next.CardSubtitle, 13, Theme.Subtle, lines: 2).With(t => t.TextWrapping = TextWrapping.Wrap)), 1)),
            Row(10, Primary("Play Now", Icons.Play, c.PlayNext), Secondary("Cancel", null, c.CancelUpNext)))
            .At(HorizontalAlignment.Right, VerticalAlignment.Bottom).Bind(b => b.Margin = new(16, 16, 24, ShowsControls ? 112 : 24));
    }

    private Border StillWatching()
    {
        var words = Label("", modes.IsMini ? 12 : 14, Theme.Subtle).Centered().Bind(t => t.Text = $"Pausing in {Text.Plural(c.StillWatchingLeft ?? 0, "second")} so you don't miss anything.");
        return (modes.IsMini ? Card(300, Label("Still watching?", 15, weight: Theme.Bold).Centered(), Secondary("I'm Still Here", null, c.NoteActivity).With(b => b.HorizontalAlignment = HorizontalAlignment.Center)).With(b => b.Padding = new(12))
            : Card(400, CardIcon(Icons.Moon), Label("Still watching?", 22, weight: Theme.Heavy).Centered(), words, CenterButtons(Primary("I'm Still Here", Icons.Sun, c.NoteActivity)))).Middle();
    }

    /// <summary>The last minutes of the sleep timer, while the sound fades: a quick way to keep going.</summary>
    private Border FadingBanner() => Box(Row(11,
        Icon(Icons.Moon, 15, Look.Current.Accent),
        Label("", 14, lines: 1).Bind(t => t.Text = $"Pausing in {Text.Time(Math.Ceiling(c.SleepTimer.Remaining))}"),
        Secondary($"+{SleepTimer.Snooze} min", null, c.Snooze).With(b => b.Padding = new(13, 6, 13, 7)),
        modes.IsMini ? null : Secondary("Cancel", null, c.SleepTimer.Cancel, Theme.Clear).With(b => b.Padding = new(13, 6, 13, 7))), Theme.Argb(0xB3000000), 24, 16, 6)
        .At(HorizontalAlignment.Center, modes.IsMini ? VerticalAlignment.Bottom : VerticalAlignment.Top).Margin(0, modes.IsMini ? 0 : 66, 0, modes.IsMini ? 10 : 0);

    /// <summary>After the sleep timer paused playback.</summary>
    private Border SleptCard()
    {
        var doze = c.LastDoze;
        return Card(470,
            CardIcon(Icons.Moon),
            Label("Sleep well", 22, weight: Theme.Heavy).Centered(),
            Label(doze == null ? "The sleep timer paused playback and saved your place."
                : $"You seemed to doze off at {Text.Time(doze.Position)}{(doze.Item.Code is { } code ? $" in {code}" : "")}. Pillowcast remembers where.", 14, Theme.Subtle).Centered(),
            CenterButtons(
                Primary("Keep Watching", Icons.Play, c.Play),
                Secondary($"+{SleepTimer.Snooze} min", Icons.Clock, c.Snooze),
                doze == null ? null : Secondary("Back to Where I Dozed Off", Icons.History, c.ReturnToDoze))).Middle();
    }

    private Border ErrorCard() => Card(modes.IsMini ? 320 : 440,
        modes.IsMini ? null : CardIcon(Icons.Error, Theme.Offline),
        Label(c.ErrorMessage, 14).Centered(),
        CenterButtons(c.CanRetry ? Primary("Try Again", Icons.Refresh, c.Retry) : null, Secondary("Close", null, Close))).Middle();

    // Panels

    /// <summary>Menus open at the side, so the picture stays in view.</summary>
    private Grid SidePanel(Panel open)
    {
        FrameworkElement content = open switch
        {
            Panel.Sleep => SleepPanel(),
            Panel.Tracks => Live(TracksPanel),
            Panel.Speed => Live(SpeedPanel),
            Panel.More => Live(MorePanel),
            _ => KeysPanel(),
        };
        var close = IconButton("Close", Icons.Close, () =>
        {
            Open(null);
            TakeFocus();
        }, 13).At(HorizontalAlignment.Right, VerticalAlignment.Top).Margin(0, 12, 12, 0);
        var side = Layers(Scroll(new Border { Child = content, Padding = new(14, 18, 14, 18) }), close);
        (side.Width, side.HorizontalAlignment, side.Background) = (Math.Min(400, Effect.Untracked(() => ui.Width) * 0.92), HorizontalAlignment.Right, Look.Current.Surface.Fade(0.98).Brush());
        side.Loaded += (_, _) => close.Focus(FocusState.Programmatic);
        return side;
    }

    private static TextBlock PanelTitle(string text) => Label(text, 20, weight: Theme.Heavy).Heading().Margin(10, 0, 44, 0);
    private static TextBlock PanelHeading(string text) => SectionTitle(text).Margin(10, 20, 10, 8);

    private static FrameworkElement OptionRow(string title, bool chosen, Action click, string? subtitle = null) =>
        ListRow(title, subtitle, trailing: chosen ? Icon(Icons.Check, 15, Look.Current.Accent) : null, click: click).With(r => AutomationProperties.SetItemStatus(r, chosen ? "Chosen" : ""));

    private StackPanel SleepPanel()
    {
        var timer = c.SleepTimer;
        void Run(string message, Action action)
        {
            action();
            c.Flash(message);
            Open(null);
            TakeFocus();
        }
        Button Option(SleepCommand command, string text, bool chosen) => Chip(text, chosen, () => Run(command.Confirmation, () => command.Apply(timer)));
        return Column(0,
            PanelTitle("").Bind(t => t.Text = timer.Mode switch { SleepMode.Off => "Sleep timer", SleepMode.Countdown => $"Sleeping in {timer.ShortLabel}", _ => timer.EndOfItemLabel }),
            Label($"Counts down only while the video plays.{(timer.FadesOut ? $" The sound fades out over the last {Text.Minutes((int)Math.Round(SleepTimer.FadeDuration / 60))}." : "")}", 13, Theme.Subtle).Margin(10, 6, 10, 0),
            Live(() => !timer.IsActive ? null : Wrap(9,
                timer.Mode == SleepMode.Countdown ? Secondary($"+{SleepTimer.Snooze} Minutes", null, () => Run($"Added {SleepTimer.Snooze} minutes", () => timer.Extend(SleepTimer.Snooze))) : null,
                Secondary("Turn Off", Icons.Close, () => Run("Sleep timer off", timer.Cancel))).Margin(10, 14, 10, 0)),
            PanelHeading("Sleep in"),
            Live(() => Wrap(8, [.. SleepTimer.Presets.Select(m => Option(new SleepCommand.Minutes(m), Text.Minutes(m), timer.Mode == SleepMode.Countdown && timer.ChosenMinutes == m))])).Margin(10, 0, 10, 0),
            PanelHeading("Or stop"),
            Live(() => Wrap(8, [.. Enumerable.Range(0, c.Item?.IsEpisode == true || c.IsSleepMix ? 4 : 1).Select(n =>
                Option(new SleepCommand.AfterEpisodes(n), n == 0 ? "When this video ends" : $"After {Text.Plural(n, "more episode")}", timer.Mode == SleepMode.EndOfItem && timer.ItemsLeft == n))])).Margin(10, 0, 10, 0));
    }

    private StackPanel TracksPanel()
    {
        var panel = Column(0, PanelTitle("Audio and subtitles"), PanelHeading("Audio"));
        if (c.AudioStreams.Count == 0) panel.Children.Add(ListRow("This video has no sound."));
        foreach (var s in c.AudioStreams) panel.Children.Add(OptionRow(s.Label, s.Id == c.SelectedAudio, () => c.SelectAudio(s.Id)));
        panel.Children.Add(PanelHeading("Subtitles"));
        panel.Children.Add(OptionRow("Off", c.SelectedSubtitle == null, () => c.SelectSubtitle(null)));
        foreach (var s in c.SubtitleStreams) panel.Children.Add(OptionRow(s.Label, s.Id == c.SelectedSubtitle, () => c.SelectSubtitle(s.Id), s.Forced ? "Forced" : null));
        return panel;
    }

    private StackPanel SpeedPanel()
    {
        var panel = Column(0, PanelTitle("Speed").Margin(10, 0, 44, 10));
        foreach (var s in PlayerController.Speeds)
            panel.Children.Add(OptionRow(s == 1 ? "Normal" : SpeedLabel(s), s == c.Speed, () =>
            {
                c.ChooseSpeed(s);
                Open(null);
                TakeFocus();
            }));
        return panel;
    }

    private StackPanel MorePanel()
    {
        void Then(Action action)
        {
            Open(null);
            TakeFocus();
            action();
        }
        return Column(0,
            PanelTitle("More").Margin(10, 0, 44, 10),
            ToggleRow("Dim screen", () => c.IsScreenDimmed, _ => Then(c.ToggleScreenDimmed), "The picture goes dark while the sound plays on", Icons.Dim),
            ToggleRow("Private viewing", () => c.IsPrivate, _ => c.TogglePrivate(), "Don't change watch history or Continue Watching", Icons.Hidden, () => !c.IsSleepMix),
            c.IsSleepMix && c.Item?.IsEpisode == true ? ListRow("Never play this episode in the mix", "Skips to another one", Icons.Block, click: () => Then(() => c.NeverPlayInMix().Go())) : null,
            PrefToggle("Play the next episode automatically", Prefs.Autoplay, icon: Icons.List),
            PrefToggle("Bedtime look", Prefs.BedtimeLook, "Dim and warm the picture as the sleep timer ends", Icons.Sun),
            ToggleRow("Keep on top of other windows", () => WindowModes.KeepOnTop, _ => modes.ToggleKeepOnTop(), icon: Icons.Pin),
            ChoiceRow("Mini player see-through", () => Prefs.Double(Prefs.MiniOpacity), [.. WindowModes.Opacities.Select(o => (o, o == 1 ? "Solid" : $"{Math.Round((1 - o) * 100)}%"))], o => Prefs.Set(Prefs.MiniOpacity, o)),
            ListRow("Speed", SpeedLabel(c.Speed), Icons.Speed, click: () => Open(Panel.Speed)),
            c.LastDoze != null ? ListRow("Back to where I dozed off", icon: Icons.History, click: () => Then(c.ReturnToDoze)) : null,
            ListRow("Keyboard shortcuts", icon: Icons.Keyboard, click: () => Open(Panel.Keys)));
    }

    private static StackPanel KeysPanel()
    {
        var panel = Column(0, PanelTitle("Keyboard shortcuts").Margin(10, 0, 44, 8));
        foreach (var (key, action) in new[]
        {
            ("Space or K", "Play or pause"), ("← / →  or  J / L", "Back 10 / forward 30 seconds"), ("↑ / ↓", "Volume"), ("M", "Mute"), ("F", "Full screen"), ("N", "Next episode"),
            ("S", "Skip the intro or credits"), ("[ / ] / \\", "Slower / faster / normal speed"), ("T", "Sleep timer"), ("Z", "Snooze: 15 more minutes"), ("D", "Dim the screen; the sound plays on"),
            ("Ctrl+Shift+M", "Mini player"), ("Ctrl+Shift+L", "Let clicks through the mini player"), ("Ctrl+Shift+T", "Keep on top"), ("Ctrl+Shift+P", "Private viewing"), ("Esc", "Leave full screen, or close the player"), ("?", "This list"),
        }) panel.Children.Add(Column(1, Label(key, 14, weight: Theme.SemiBold), Label(action, 13, Theme.Subtle)).Margin(10, 6, 10, 6));
        return panel;
    }
}

/// <summary>
/// Whether someone moved the mouse. Windows also says so when something moves under a mouse that's still, and when the
/// pointer is hidden (see RefreshPointer).
/// </summary>
public sealed class MouseWatch
{
    private Windows.Foundation.Point last;

    public bool Moved(Windows.Foundation.Point to)
    {
        if (Math.Abs(to.X - last.X) + Math.Abs(to.Y - last.Y) < 3) return false;
        last = to;
        return true;
    }
}

/// <summary>Where the mouse pointer can be hidden.</summary>
public sealed partial class Stage : Grid
{
    private bool hidden;

    public void HidesPointer(bool hide)
    {
        if (hide == hidden) return;
        hidden = hide;
        ProtectedCursor = hide ? Native.NoPointer : InputSystemCursor.Create(InputSystemCursorShape.Arrow);
        Native.RefreshPointer();
    }
}

/// <summary>Lets a screen reader say where the video is, and move in it.</summary>
public sealed partial class TimelineBar(PlayerController player) : ContentControl
{
    protected override Microsoft.UI.Xaml.Automation.Peers.AutomationPeer OnCreateAutomationPeer() => new Peer(this, player);

    private sealed partial class Peer(TimelineBar owner, PlayerController player) : Microsoft.UI.Xaml.Automation.Peers.FrameworkElementAutomationPeer(owner), Microsoft.UI.Xaml.Automation.Provider.IRangeValueProvider
    {
        protected override object GetPatternCore(Microsoft.UI.Xaml.Automation.Peers.PatternInterface pattern) =>
            pattern == Microsoft.UI.Xaml.Automation.Peers.PatternInterface.RangeValue ? this : base.GetPatternCore(pattern);
        protected override Microsoft.UI.Xaml.Automation.Peers.AutomationControlType GetAutomationControlTypeCore() => Microsoft.UI.Xaml.Automation.Peers.AutomationControlType.Slider;

        public bool IsReadOnly => false;
        public double LargeChange => 30;
        public double SmallChange => 10;
        public double Minimum => 0;
        public double Maximum => player.Duration;
        public double Value => player.CurrentTime;
        public void SetValue(double value) => player.Seek(value);
    }
}
