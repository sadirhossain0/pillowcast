using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Pillowcast.Tests;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;
using Windows.System;

namespace Pillowcast;

/// <summary>
/// The whole app against a stand-in Plex server: signs in, looks at every screen, plays, and falls asleep. Uses the real
/// keyboard and mouse where it matters, and takes pictures of the real screen. Only in builds made with -p:UITest=true.
/// <code>pillowcast.exe --out folder</code>
/// </summary>
internal static partial class UITest
{
    public static readonly List<string> Opened = [];
    private static string output = "";
    private static readonly FakePlex fake = new();
    private static MainWindow window = null!;
    private static AppModel app = null!;
    private static PlayerController Player => app.Player ?? throw new InvalidOperationException("Nothing is playing.");

    public static string Prepare(string[] args)
    {
        output = Path.GetFullPath(args.SkipWhile(a => a != "--out").Skip(1).FirstOrDefault() ?? "ui-test");
        Directory.CreateDirectory(output);
        File.WriteAllText(Path.Combine(output, "log.txt"), "");
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log($"CRASH {e.ExceptionObject}");
        PlexIdentity.PlexTv = PlexIdentity.AppPlexTv = fake.Base;
        fake.Picture = Artwork;
        return Directory.CreateTempSubdirectory("pillowcast-ui").FullName;
    }

    private static void Log(string text) => File.AppendAllText(Path.Combine(output, "log.txt"), $"{DateTime.Now:HH:mm:ss.f} {text}\n");

    public static async Task Run(MainWindow main)
    {
        (window, app) = (main, main.App);
        Application.Current.UnhandledException += (_, e) => Log($"UNHANDLED {e.Exception}");
        app.Notice += text => Log($"notice: {text}");
        Environment.ExitCode = 1;
        try
        {
            await Everything();
            Log(problems == 0 ? "PASSED" : $"{problems} problems");
            Environment.ExitCode = problems == 0 ? 0 : 1;
        }
        catch (Exception e)
        {
            await Shot("failed");
            Log($"FAILED {e}\n{app.Phase} {app.Message}\npages {string.Join(", ", window.Ui.Stack.Select(s => s.Page.Key))}");
            if (app.Player is { } p) Log($"player: {p.Item?.RatingKey} at {p.CurrentTime} of {p.Duration}, playing {p.IsPlaying}, buffering {p.IsBuffering}, error {p.ErrorMessage}");
            Log($"keyboard: {FocusManager.GetFocusedElement(window.Root.XamlRoot)}, in front: {GetForegroundWindow() == window.Modes.Handle}");
            Log($"on screen: {string.Join(" | ", All().Select(Name).Where(n => n.Length > 0).Distinct())}");
            Log(string.Join("\n", fake.Requests.TakeLast(15)));
        }
        window.Close();
    }

    private static int problems;

    /// <summary>Something the rest doesn't depend on: when it fails, the test still tries the rest.</summary>
    private static async Task Part(string what, Func<Task> work)
    {
        try { await work(); }
        catch (Exception e)
        {
            problems++;
            Log($"PROBLEM with {what}: {e.Message} (page {window.Root.ActualWidth} x {window.Root.ActualHeight})");
            await Shot($"problem-{problems}");
        }
    }

    private static async Task Everything()
    {
        app.Bootstrap().Go();
        window.ComeToFront();
        await Until("the window", () => window.Root.XamlRoot != null);

        await See("Sign in with Plex");
        await Shot("01-sign-in");
        await Click("Sign in with Plex");
        await See("Set up bedtime");
        Check(Opened.Count == 1, "the sign-in page opened in the browser");
        await Shot("02-bedtime-setup");
        await Click("Start Go to Sleep with the screen dimmed");
        Check(Prefs.Bool(Prefs.GoToSleepDims), "the switch");
        await Click("Done");
        await Until("the dialog closing", () => !window.Ui.IsDialogOpen);
        await See("Continue Watching");
        await Until("the profiles", () => app.Profiles.Count > 0);
        await Shot("03-home");

        foreach (var look in new[] { Look.TopTen, Look.Ember, Look.Sidebar })
        {
            Prefs.Set(Prefs.Look, look.Key);
            await See(look == Look.TopTen ? "Your Top 3" : "Continue Watching");
            if (look != Look.Sidebar) await Shot($"03-home-{look.Key}");
            if (look != Look.TopTen) continue;
            ((UIElement)await See("Your Top 3")).StartBringIntoView(new() { AnimationDesired = false, VerticalAlignmentRatio = 0 });
            await Shot("03-home-topTen-lower");
        }

        // The other main pages
        await Click("Movies");
        await See("2 titles");
        await See("The Quiet Harbor");
        await Shot("04-library");
        await Click("Collections");
        await See("No collections in this library.");
        await Click("Playlists");
        await See("Wind Down");
        await Click("Search");
        ((TextBox)await See("Search", e => e is TextBox)).Text = "harbor";
        await See("The Quiet Harbor");
        await Shot("05-search");
        await Click("Settings");
        await See("Streaming quality");
        await Shot("06-settings");
        await Click("Switch Profile");
        await See("Who's watching?");
        await Shot("07-profiles");
        await Click("Close");
        await Until("the dialog closing", () => !window.Ui.IsDialogOpen);

        // Looking after the server
        await Click("Server Settings");
        await See("Friendly name");
        await See("Bedroom TV", contains: true);
        await Shot("08-server-settings");
        await Click("Friendly name");
        ((TextBox)await See("Friendly name", e => e is TextBox)).Text = "Attic";
        await Click("Save");
        await Until("the new name", () => fake.Settings["FriendlyName"] == "Attic");
        await Until("the dialog closing", () => !window.Ui.IsDialogOpen);
        Press(VirtualKey.Escape);
        await Until("Esc going back", () => window.Ui.Stack.Count == 1);

        // A show, and managing it
        await Click("Home");
        await Click("TV Shows");
        await Click("Sleepy Hollow Lane");
        await See("Play Next Episode");
        await See("Season 1");
        await Shot("09-show");
        await Click("Add to Sleep Mix");
        await See("In Sleep Mix");
        await Click("Manage");
        await Click("Delete…");
        await See("all 3 episode files", contains: true);
        await Click("Cancel");
        await Until("the dialog closing", () => !window.Ui.IsDialogOpen);
        Check(!fake.Requests.Any(r => r.StartsWith("DELETE")), "nothing deleted");
        await Click("Manage");
        await Click("Edit Title and Summary");
        ((TextBox)await See("Summary", e => e is TextBox)).Text = "Very quiet indeed.";
        await Shot("10-edit");
        await Click("Save");
        await See("Very quiet indeed.");
        await Click("Sleepy Hollow Lane, Season 1");
        await See("S1 · E2 Crickets");
        await Shot("11-season");
        Press(VirtualKey.Escape);
        await See("Seasons");

        // Playing: episode 2, from 0:12
        await Click("Play Next Episode");
        await Until("episode 2 playing from where it was left", () => app.Player is { IsPlaying: true, IsBuffering: false, CurrentTime: > 13 });
        Check(Player.Item?.RatingKey == "212", "episode 2");
        Check(Math.Abs(Player.Duration - 40) < 1.5, "its length");
        await Until("a position report", () => fake.Timelines.Any(t => t["ratingKey"] == "212" && t["state"] == "playing"));
        Player.Seek(4);
        await Until("the video on the screen", async () => (await Colours()) > 4);
        await Shot("12-player");

        // The keyboard
        Press(VirtualKey.Space);
        await Until("Space pausing", () => !Player.IsPlaying);
        Press(VirtualKey.K);
        await Until("K playing", () => Player.IsPlaying);
        Player.Seek(5);
        await Task.Delay(300);
        Press(VirtualKey.Right);
        await Until("→ skipping", () => Player.CurrentTime is > 33 and < 39);
        Player.Seek(3);
        var volume = Player.Volume;
        Press(VirtualKey.Down);
        await Until("↓ turning it down", () => Player.Volume < volume);
        Press(VirtualKey.M);
        await Until("M muting", () => Player.IsMuted);
        Press(VirtualKey.M);
        var before = window.AppWindow.Size;
        var page = window.Root.ActualHeight;
        Press(VirtualKey.F);
        await Until("F filling the screen", () => window.Modes.IsFullScreen && window.AppWindow.Size != before);
        await Shot("13-full-screen");
        Press(VirtualKey.Escape);
        await Until("Esc leaving full screen", () => !window.Modes.IsFullScreen && window.AppWindow.Size == before);
        await Part("the title bar", () => Until("the page below the title bar", () => Math.Abs(window.Root.ActualHeight - page) < 1, 5));
        Player.Seek(3);
        Press(VirtualKey.M, VirtualKey.Control, VirtualKey.Shift);
        await Until("the mini player", () => window.Modes.IsMini && window.AppWindow.Size.Width < before.Width / 2);
        Prefs.Set(Prefs.MiniOpacity, 0.7);
        await Shot("14-mini", wholeScreen: true);
        Press(VirtualKey.Escape);
        await Until("the full window again", () => !window.Modes.IsMini && window.AppWindow.Size == before);
        await Part("the title bar", () => Until("the page below the title bar", () => Math.Abs(window.Root.ActualHeight - page) < 1, 5));

        // The mouse: one click pauses, a double click fills the screen and leaves the video as it was
        Player.Seek(3);
        await Task.Delay(500);
        Mouse(0.5, 0.45);
        await Task.Delay(300);
        ClickMouse();
        await Until("a click pausing", () => !Player.IsPlaying);
        await Task.Delay(700);
        ClickMouse();
        await Until("a click playing", () => Player.IsPlaying);
        await Task.Delay(700);
        ClickMouse();
        ClickMouse();
        await Until("a double click filling the screen", () => window.Modes.IsFullScreen);
        await Until("still playing", () => Player.IsPlaying);
        await Task.Delay(700);
        Press(VirtualKey.F);
        await Until("the window again", () => !window.Modes.IsFullScreen);
        await Part("the title bar", () => Until("the page below the title bar", () => Math.Abs(window.Root.ActualHeight - page) < 1, 5));
        await Part("the pointer", async () =>
        {
            Player.Seek(3);
            Mouse(0.5, 0.5);
            await Task.Delay(500);
            var arrow = PointerShape;
            Log($"the pointer: {arrow}");
            try { await Until("the pointer hiding", () => PointerShape != arrow, 6); }
            catch (TimeoutException)
            {
                // What would work, for the log.
                Native.HidePointer();
                Log($"told again: {PointerShape}");
                await Task.Delay(300);
                Log($"a little later: {PointerShape}");
                Mouse(0.5, 0.5, really: false);
                await Task.Delay(300);
                Log($"moved without input: {PointerShape}");
                mouse_event(1, 1, 0, 0, 0);
                await Task.Delay(300);
                Log($"moved with input: {PointerShape}");
                throw;
            }
            Log($"the pointer: {PointerShape}");
            Mouse(0.5, 0.45);
            await Until("the pointer back", () => PointerShape == arrow, 10);
        });

        // Menus
        await Part("the menus", async () =>
        {
            Player.Seek(3);
            Press(VirtualKey.T);
            await See("SLEEP IN");
            await Shot("15-sleep-timer");
            await Click("30 min");
            await Until("the timer", () => Player.SleepTimer is { Mode: SleepMode.Countdown, ChosenMinutes: 30 });
            await Click("Audio and subtitles");
            await Click("English (SRT)");
            await Until("subtitles", () => Player.SelectedSubtitle == 3);
            await Shot("16-subtitles");
            await Click("Close");
            await Click("More");
            await See("Private viewing");
            await Shot("17-more");
            Press(VirtualKey.Escape);
            await Until("Esc closing the menu", () => !Shows("Private viewing"));
            Check(app.Player != null, "Esc closed only the menu");
        });

        // The last minutes
        await Part("the last minutes", async () =>
        {
            Player.Seek(3);
            Player.SleepTimer.Start(1);
            await See("+15 min");
            for (var i = 0; i < 50; i++) Player.SleepTimer.Advance(1);
            await Until("the bedtime look", () => Player.BedtimeLevel > 0.5);
            await Task.Delay(1000);
            await Shot("18-fading");
            await Click("+15 min");
            await Until("more time", () => Player.SleepTimer.Remaining > 800);
        });

        // On to the next one
        await Part("the next episode", async () =>
        {
            Player.Seek(33);
            await Until("episode 3", () => app.Player is { IsPlaying: true, IsBuffering: false } p && p.Item?.RatingKey == "213", 60);
            await Until("episode 2 watched", () => fake.Scrobbled.Contains("212"));

            // Sleeping when this one ends
            app.Open("pillowcast://sleep?end").Go();
            await Until("the end-of-video timer", () => Player.SleepTimer.Mode == SleepMode.EndOfItem);
            Player.Seek(36);
            await See("Sleep well");
            await Shot("19-sleep-well");
            Press(VirtualKey.Escape);
            await Until("Esc closing the player", () => app.Player == null);
            await See("Play Next Episode");
            await Until("episode 3 watched", () => fake.Scrobbled.Contains("213"));
        });
        app.ClosePlayer();

        // Closing and starting several, as fast as it goes
        for (var i = 0; i < 5; i++)
        {
            app.Play(new PlayRequest("211", FakePlex.Machine));
            await Task.Delay(i * 250);
            app.ClosePlayer();
        }

        // Go to Sleep plays the Sleep Mix, with the screen dimmed
        await Part("Go to Sleep", async () =>
        {
            Press(VirtualKey.Escape);
            await Click("Home");
            await Click("Go to Sleep");
            await Until("the Sleep Mix", () => app.Player is { IsSleepMix: true, IsPlaying: true, IsScreenDimmed: true } p && p.SleepTimer.ChosenMinutes == 60);
        });
        app.ClosePlayer();

        // A small window
        window.AppWindow.Resize(new(620, 700));
        await Task.Delay(600);
        await Shot("20-narrow");
        await Click("Sleep Mix");
        await See("Start the Sleep Mix");
        await Shot("21-narrow-mix");
        await Task.Delay(500);
    }

    // Looking

    private static IEnumerable<DependencyObject> Under(DependencyObject from)
    {
        if (from is UIElement { Visibility: Visibility.Collapsed }) yield break;
        yield return from;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(from); i++)
            foreach (var child in Under(VisualTreeHelper.GetChild(from, i))) yield return child;
    }

    /// <summary>What's in front comes first.</summary>
    private static IEnumerable<DependencyObject> All() =>
        VisualTreeHelper.GetOpenPopupsForXamlRoot(window.Root.XamlRoot).Where(p => p.Child != null).SelectMany(p => Under(p.Child)).Concat(Under(window.Root));

    private static string Name(DependencyObject e) => AutomationProperties.GetName(e) is { Length: > 0 } name ? name : e switch
    {
        TextBlock t => t.Text,
        ContentControl { Content: string s } => s,
        _ => "",
    };

    private static DependencyObject? Find(string text, Func<DependencyObject, bool>? kind = null, bool contains = false) =>
        All().ToList().FirstOrDefault(e => (kind == null || kind(e)) && (contains ? Name(e).Contains(text) : Name(e) == text));

    private static bool Shows(string text) => Find(text) != null;

    private static async Task<DependencyObject> See(string text, Func<DependencyObject, bool>? kind = null, bool contains = false)
    {
        DependencyObject? found = null;
        await Until($"“{text}” on the screen", () => (found = Find(text, kind, contains)) != null);
        return found!;
    }

    private static Task Until(string what, Func<bool> done, int seconds = 30) => Until(what, () => Task.FromResult(done()), seconds);

    private static async Task Until(string what, Func<Task<bool>> done, int seconds = 30)
    {
        var end = Environment.TickCount64 + seconds * 1000;
        while (!await done())
        {
            if (Environment.TickCount64 > end) throw new TimeoutException($"Timed out waiting for {what}.");
            await Task.Delay(50);
        }
        Log($"ok: {what}");
    }

    private static void Check(bool right, string what)
    {
        if (!right) throw new InvalidOperationException($"Wrong: {what}.");
        Log($"ok: {what}");
    }

    // Doing

    private static async Task Click(string text)
    {
        var control = (Control)await See(text, e => e is Button or ToggleSwitch && ((Control)e).IsEnabled);
        // As Windows' own accessibility tools press it.
        var peer = FrameworkElementAutomationPeer.CreatePeerForElement(control);
        if (peer.GetPattern(PatternInterface.Invoke) is IInvokeProvider press) press.Invoke();
        else ((IToggleProvider)peer.GetPattern(PatternInterface.Toggle)).Toggle();
        await Task.Delay(50);
    }

    [LibraryImport("user32.dll")] private static partial void keybd_event(byte key, byte scan, uint flags, nint extra);
    [LibraryImport("user32.dll")] private static partial void mouse_event(uint flags, int x, int y, uint data, nint extra);
    [LibraryImport("user32.dll")] private static partial int SetCursorPos(int x, int y);
    [LibraryImport("user32.dll")] private static partial nint GetForegroundWindow();

    private static void Press(VirtualKey key, params VirtualKey[] with)
    {
        if (GetForegroundWindow() != window.Modes.Handle)
        {
            Log("Pillowcast isn't in front: bringing it there");
            window.ComeToFront();
        }
        // The arrows are "extended" keys; without that they're the number pad's.
        uint extended = key is VirtualKey.Left or VirtualKey.Right or VirtualKey.Up or VirtualKey.Down ? 1u : 0;
        foreach (var k in with) keybd_event((byte)k, 0, 0, 0);
        keybd_event((byte)key, 0, extended, 0);
        keybd_event((byte)key, 0, extended | 2, 0);
        foreach (var k in with) keybd_event((byte)k, 0, 2, 0);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Pointer { public int Size, Flags; public nint Shape; public int X, Y; }
    [LibraryImport("user32.dll")] private static partial int GetCursorInfo(ref Pointer pointer);

    private static nint PointerShape
    {
        get
        {
            var pointer = new Pointer { Size = Marshal.SizeOf<Pointer>() };
            return GetCursorInfo(ref pointer) != 0 && (pointer.Flags & 1) != 0 ? pointer.Shape : 0;
        }
    }

    private static void Mouse(double x, double y, bool really = true)
    {
        var (at, size) = (window.AppWindow.Position, window.AppWindow.Size);
        _ = SetCursorPos(at.X + (int)(size.Width * x), at.Y + (int)(size.Height * y));
        if (really) mouse_event(1, 1, 1, 0, 0);
    }

    private static void ClickMouse()
    {
        mouse_event(2, 0, 0, 0, 0);
        mouse_event(4, 0, 0, 0, 0);
    }

    // Pictures

    [LibraryImport("user32.dll")] private static partial nint GetDC(nint window);
    [LibraryImport("user32.dll")] private static partial int ReleaseDC(nint window, nint dc);
    [LibraryImport("user32.dll")] private static partial int GetSystemMetrics(int index);
    [LibraryImport("gdi32.dll")] private static partial nint CreateCompatibleDC(nint dc);
    [LibraryImport("gdi32.dll")] private static partial nint CreateCompatibleBitmap(nint dc, int width, int height);
    [LibraryImport("gdi32.dll")] private static partial nint SelectObject(nint dc, nint what);
    [LibraryImport("gdi32.dll")] private static partial int BitBlt(nint to, int x, int y, int width, int height, nint from, int fromX, int fromY, uint how);
    [LibraryImport("gdi32.dll")] private static partial int GetDIBits(nint dc, nint bitmap, uint start, uint lines, byte[] bits, int[] info, uint usage);
    [LibraryImport("gdi32.dll")] private static partial int DeleteObject(nint what);
    [LibraryImport("gdi32.dll")] private static partial int DeleteDC(nint dc);

    /// <summary>The screen itself, video included.</summary>
    private static (byte[] Pixels, int Width, int Height) Capture(bool wholeScreen)
    {
        var (screenWidth, screenHeight) = (GetSystemMetrics(0), GetSystemMetrics(1));
        var (at, size) = (window.AppWindow.Position, window.AppWindow.Size);
        var (x, y) = wholeScreen ? (0, 0) : (Math.Max(0, at.X), Math.Max(0, at.Y));
        var width = wholeScreen ? screenWidth : Math.Min(size.Width, screenWidth - x);
        var height = wholeScreen ? screenHeight : Math.Min(size.Height, screenHeight - y);
        var screen = GetDC(0);
        var memory = CreateCompatibleDC(screen);
        var bitmap = CreateCompatibleBitmap(screen, width, height);
        var old = SelectObject(memory, bitmap);
        BitBlt(memory, 0, 0, width, height, screen, x, y, 0x40CC0020);
        SelectObject(memory, old);
        var pixels = new byte[width * height * 4];
        // BITMAPINFOHEADER: its size, width, height from the top down, one plane of 32 bits, and nothing else.
        GetDIBits(memory, bitmap, 0, (uint)height, pixels, [40, width, -height, 1 | 32 << 16, 0, 0, 0, 0, 0, 0, 0], 0);
        DeleteObject(bitmap);
        DeleteDC(memory);
        _ = ReleaseDC(0, screen);
        return (pixels, width, height);
    }

    /// <summary>How many clearly different colours a line across the middle has. The clip shows colour bars.</summary>
    private static Task<int> Colours()
    {
        var (pixels, width, height) = Capture(false);
        HashSet<int> seen = [];
        for (var x = 0; x < width; x += 4)
        {
            var i = (height * 2 / 5 * width + x) * 4;
            seen.Add(pixels[i] / 86 | pixels[i + 1] / 86 << 4 | pixels[i + 2] / 86 << 8);
        }
        return Task.FromResult(seen.Count);
    }

    private static async Task Shot(string name, bool wholeScreen = false)
    {
        await Task.Delay(700);
        var (pixels, width, height) = Capture(wholeScreen);
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, (uint)width, (uint)height, 96, 96, pixels);
        await encoder.FlushAsync();
        var png = new byte[stream.Size];
        await stream.GetInputStreamAt(0).ReadAsync(png.AsBuffer(), (uint)png.Length, InputStreamOptions.None);
        File.WriteAllBytes(Path.Combine(output, $"{name}.png"), png);
        Log($"picture: {name}");
    }

    /// <summary>A soft gradient of its own for every picture, as a bitmap file.</summary>
    private static byte[] Artwork(string path)
    {
        var tall = !path.Contains("/art/") && !path.Contains("21");
        var (width, height) = tall ? (80, 120) : (160, 90);
        var seed = path.Aggregate(7, (h, c) => unchecked(h * 31 + c)) & 0xFFFF;
        var file = new byte[54 + width * height * 4];
        using var writer = new BinaryWriter(new MemoryStream(file));
        writer.Write("BM"u8);
        foreach (var n in new[] { file.Length, 0, 54, 40, width, height, 1 | 32 << 16, 0, 0, 2835, 2835, 0, 0 }) writer.Write(n);
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x++)
            {
                double Wave(double phase) => 0.5 + 0.5 * Math.Sin(phase + 2.2 * y / height + 1.1 * x / width);
                writer.Write((byte)(50 + 150 * Wave(seed % 7)));
                writer.Write((byte)(30 + 110 * Wave(seed % 11)));
                writer.Write((byte)(50 + 140 * Wave(seed % 5)));
                writer.Write((byte)255);
            }
        return file;
    }
}
