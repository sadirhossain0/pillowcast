using System.Globalization;
using System.Runtime.InteropServices;

namespace Pillowcast;

/// <summary>Plays with mpv, which handles nearly every file as it is.</summary>
public sealed unsafe partial class MpvEngine : IEngine
{
    private const string Lib = "libmpv-2";
    [LibraryImport(Lib)] private static partial nint mpv_create();
    [LibraryImport(Lib)] private static partial int mpv_initialize(nint handle);
    [LibraryImport(Lib)] private static partial void mpv_terminate_destroy(nint handle);
    [LibraryImport(Lib)] private static partial void mpv_free(nint data);
    [LibraryImport(Lib)] private static partial void mpv_wakeup(nint handle);
    [LibraryImport(Lib)] private static partial nint mpv_error_string(int error);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial int mpv_set_option_string(nint handle, string name, string value);
    [LibraryImport(Lib)] private static partial int mpv_command_async(nint handle, ulong id, nint* args);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial int mpv_observe_property(nint handle, ulong id, string name, int format);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial int mpv_get_property(nint handle, string name, int format, out long value);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial int mpv_request_log_messages(nint handle, string level);
    [LibraryImport(Lib)] private static partial Event* mpv_wait_event(nint handle, double timeout);

    [StructLayout(LayoutKind.Sequential)]
    private struct Event { public int Id, Error; public ulong Reply; public nint Data; }
    [StructLayout(LayoutKind.Sequential)]
    private struct EventProperty { public nint Name; public int Format; public nint Data; }
    [StructLayout(LayoutKind.Sequential)]
    private struct EventEndFile { public int Reason, Error; }
    [StructLayout(LayoutKind.Sequential)]
    private struct EventLog { public nint Prefix, Level, Text; }

    private const int FormatFlag = 3, FormatInt64 = 4, FormatDouble = 5;

    static MpvEngine() => NativeLibrary.SetDllImportResolver(typeof(MpvEngine).Assembly, (name, assembly, path) =>
        name == Lib && !OperatingSystem.IsWindows() ? NativeLibrary.Load("libmpv.so.2") : 0);

    /// <summary>
    /// Multiplies the picture by a warm grey, which dims it and takes the blue out. A plain see-through layer on top
    /// could only make it darker.
    /// </summary>
    private const string BedtimeShader = """
        //!PARAM bedtime
        //!TYPE DYNAMIC float
        //!MINIMUM 0.0
        //!MAXIMUM 1.0
        0.0

        //!HOOK OUTPUT
        //!BIND HOOKED
        //!DESC bedtime look
        vec4 hook() {
            vec4 c = HOOKED_tex(HOOKED_pos);
            c.rgb *= vec3(1.0 - 0.40 * bedtime, 1.0 - 0.62 * bedtime, 1.0 - 0.80 * bedtime);
            return c;
        }
        """;

    private readonly nint handle;
    private readonly SynchronizationContext home;
    /// <summary>Several calls from different threads must not outlive the handle.</summary>
    private readonly Lock alive = new();
    private bool released;
    private double position;
    private string? openSubtitle;
    // As mpv last said, for the file that's open.
    private bool loaded, paused, starting, waitingForCache, seeking;
    private bool saidPlaying, saidBuffering = true;
    private Subtitle wanted = new Subtitle.Off();
    /// <summary>What played to its end. mpv closes it then, so going back into it has to open it again.</summary>
    private Stream? finished;
    private Stream? current;
    private string lastProblem = "";

    public IEngineListener? Listener { get; set; }
    public double Position => Volatile.Read(ref position);

    /// <summary>Where the picture is drawn, for the app to show. Changes, for example, when the graphics driver restarts.</summary>
    public event Action<nint> SwapChainChanged = _ => { };
    public nint SwapChain { get; private set; }

    /// <param name="options">More mpv options, or other values for these.</param>
    public MpvEngine(string shaderFolder, params (string Name, string Value)[] options)
    {
        home = SynchronizationContext.Current ?? throw new InvalidOperationException("The engine answers on the thread that made it, which needs a way to do that.");
        handle = mpv_create();
        if (handle == 0) throw new InvalidOperationException("mpv couldn't start.");
        var shader = Path.Combine(shaderFolder, "bedtime.glsl");
        File.WriteAllText(shader, BedtimeShader);
        var background = Prefs.String(Prefs.SubtitleBackground);
        (string, string)[] all =
        [
            ("config", "no"), ("terminal", "no"), ("idle", "yes"), ("ytdl", "no"), ("osc", "no"), ("load-scripts", "no"), ("input-default-bindings", "no"),
            ("input-vo-keyboard", "no"), ("osd-level", "0"), ("audio-client-name", "Pillowcast"), ("audio-fallback-to-null", "yes"),
            ("vo", "gpu-next"), ("glsl-shaders", shader),
            ("hwdec", Prefs.Bool(Prefs.HardwareVideo) ? "auto-safe" : "no"),
            // Enough to ride out a short hiccup without keeping the whole film in memory.
            ("cache", "yes"), ("demuxer-max-bytes", "128MiB"), ("demuxer-max-back-bytes", "32MiB"), ("network-timeout", "20"),
            ("sub-auto", "no"), ("sub-scale", (Prefs.Int(Prefs.SubtitleSize) / 100.0).ToString(CultureInfo.InvariantCulture)),
            ("sub-font", "Segoe UI"), ("sub-bold", "yes"),
            .. background == "box" ? [("sub-border-style", "background-box"), ("sub-back-color", "#A6000000"), ("sub-border-size", "0")]
                : background == "none" ? [("sub-border-size", "0"), ("sub-shadow-offset", "0")]
                : (ReadOnlySpan<(string, string)>)[("sub-border-size", "1.5"), ("sub-shadow-offset", "1.5"), ("sub-shadow-color", "#C0000000")],
            .. options,
        ];
        // Options this mpv doesn't know are left at what it does by itself.
        foreach (var (name, value) in all) mpv_set_option_string(handle, name, value);
        Check(mpv_initialize(handle));
        mpv_request_log_messages(handle, "warn");
        foreach (var (id, name) in new[] { "paused-for-cache", "seeking" }.Index()) mpv_observe_property(handle, (ulong)id + 1, name, FormatFlag);
        foreach (var (id, name) in new[] { "time-pos", "duration" }.Index()) mpv_observe_property(handle, (ulong)id + 11, name, FormatDouble);
        new Thread(Listen) { IsBackground = true, Name = "mpv" }.Start();
    }

    private static string Describe(int error) => Marshal.PtrToStringUTF8(mpv_error_string(error)) ?? $"error {error}";
    private static void Check(int error)
    {
        if (error < 0) throw new InvalidOperationException($"mpv: {Describe(error)}");
    }

    private void Command(params ReadOnlySpan<string> args)
    {
        lock (alive)
        {
            if (released) return;
            var list = stackalloc nint[args.Length + 1];
            for (var i = 0; i < args.Length; i++) list[i] = Marshal.StringToCoTaskMemUTF8(args[i]);
            list[args.Length] = 0;
            // mpv copies the text before this returns.
            mpv_command_async(handle, 0, list);
            for (var i = 0; i < args.Length; i++) Marshal.FreeCoTaskMem(list[i]);
        }
    }

    public void Set(string property, string value) => Command("set", property, value);
    private void Set(string property, double value) => Set(property, value.ToString("0.###", CultureInfo.InvariantCulture));

    // IEngine

    public void Open(Stream stream) => Open(stream, false);

    private void Open(Stream stream, bool pausedAtFirst)
    {
        current = stream;
        finished = null;
        starting = true;
        loaded = false;
        paused = pausedAtFirst;
        waitingForCache = seeking = false;
        openSubtitle = null;
        wanted = stream.Subtitle;
        Volatile.Write(ref position, stream.Start);
        Command("change-list", "http-header-fields", "clr", "");
        foreach (var (name, value) in stream.Headers) Command("change-list", "http-header-fields", "append", $"{name}: {value}");
        Set("start", stream.Start > 0 ? stream.Start.ToString("0.###", CultureInfo.InvariantCulture) : "none");
        Set("aid", stream.Audio is { } a ? $"{a + 1}" : "auto");
        Set("sid", stream.Subtitle is Subtitle.Inside(var s) ? $"{s + 1}" : "no");
        Set("pause", paused ? "yes" : "no");
        Command("loadfile", stream.Url, "replace");
        Tell();
    }

    public void Choose(int? audio, Subtitle subtitle)
    {
        Set("aid", audio is { } a ? $"{a + 1}" : "auto");
        wanted = subtitle;
        if (current != null) current = current with { Audio = audio };
        if (finished != null) finished = current;
        if (loaded) ChooseSubtitle();
    }

    private void ChooseSubtitle()
    {
        if (openSubtitle != null) Command("sub-remove");
        openSubtitle = null;
        switch (wanted)
        {
            case Subtitle.Inside(var index): Set("sid", $"{index + 1}"); break;
            case Subtitle.File(var url):
                openSubtitle = url;
                Command("sub-add", url, "select");
                break;
            default: Set("sid", "no"); break;
        }
    }

    public void Play() => Pause(false);
    public void Pause() => Pause(true);

    /// <summary>Counts at once: mpv would only say so a moment later, and a quick second press has to undo the first.</summary>
    private void Pause(bool on)
    {
        paused = on;
        Set("pause", on ? "yes" : "no");
        Tell();
    }

    public void Seek(double seconds)
    {
        Volatile.Write(ref position, seconds);
        if (loaded) Command("seek", seconds.ToString("0.###", CultureInfo.InvariantCulture), "absolute");
        else if (starting) Set("start", seconds);
        else if (finished != null) Open(finished with { Start = seconds, Subtitle = wanted }, paused);
    }

    public void SetSpeed(double speed) => Set("speed", speed);
    // mpv's volume is already closer to how loud something sounds than a plain multiplication.
    public void SetVolume(double volume) => Set("volume", Math.Clamp(volume, 0, 1) * 100);

    public void SetBedtimeLevel(double level)
    {
        // Subtitles become part of the picture, so they get dimmer too.
        Set("blend-subtitles", level > 0 ? "yes" : "no");
        Set("glsl-shader-opts", $"bedtime={level.ToString("0.###", CultureInfo.InvariantCulture)}");
    }

    /// <summary>In real pixels.</summary>
    public void SetPictureSize(int width, int height)
    {
        if (width > 0 && height > 0) Set("d3d11-composition-size", $"{width}x{height}");
    }

    public void Release()
    {
        Listener = null;
        if (SwapChain != 0) SwapChainChanged(SwapChain = 0);
        lock (alive)
        {
            if (released) return;
            released = true;
            mpv_wakeup(handle);
        }
    }

    // What mpv says

    private void Listen()
    {
        while (true)
        {
            var e = mpv_wait_event(handle, -1);
            lock (alive) if (released) break;
            switch (e->Id)
            {
                case 1: return; // Shutting down by itself.
                case 2:
                    var log = (EventLog*)e->Data;
                    lastProblem = $"{Marshal.PtrToStringUTF8(log->Prefix)}: {Marshal.PtrToStringUTF8(log->Text)?.Trim()}";
                    System.Diagnostics.Trace.WriteLine($"mpv {lastProblem}");
                    break;
                case 7:
                    var end = *(EventEndFile*)e->Data;
                    if (end.Reason is 0 or 4) Post(() => FileEnded(end.Reason == 0, end.Error, lastProblem));
                    break;
                case 8: Post(FileLoaded); break;
                case 17: // A new picture size, or a new place it's drawn.
                    var (w, h, chain) = (Number("dwidth"), Number("dheight"), Number("display-swapchain"));
                    Post(() => PictureChanged((int)w, (int)h, (nint)chain));
                    break;
                case 21:
                    var drawn = (nint)Number("display-swapchain");
                    Post(() =>
                    {
                        starting = false;
                        PictureChanged(0, 0, drawn);
                        Tell();
                    });
                    break;
                case 22:
                    var p = (EventProperty*)e->Data;
                    if (p->Format == FormatFlag && p->Data != 0) FlagChanged(e->Reply, *(int*)p->Data != 0);
                    else if (p->Format == FormatDouble && p->Data != 0) NumberChanged(e->Reply, *(double*)p->Data);
                    break;
            }
        }
        // Not on the app's thread: this waits for the sound device and the network.
        mpv_terminate_destroy(handle);
    }

    private long Number(string property) => mpv_get_property(handle, property, FormatInt64, out var value) >= 0 ? value : 0;

    private void Post(Action action) => home.Post(_ =>
    {
        if (!released) action();
    }, null);

    private void FlagChanged(ulong id, bool on) => Post(() =>
    {
        switch (id)
        {
            case 1: waitingForCache = on; break;
            default: seeking = on; break;
        }
        Tell();
    });

    private void NumberChanged(ulong id, double value)
    {
        // Often, so it doesn't bother the app: it's looked at twice a second.
        if (id == 11)
        {
            if (loaded) Volatile.Write(ref position, value);
        }
        else Post(() => Listener?.DurationKnown(value));
    }

    private void FileLoaded()
    {
        loaded = true;
        if (wanted is Subtitle.File) ChooseSubtitle();
        Tell();
    }

    private void PictureChanged(int width, int height, nint chain)
    {
        if (width > 0 && height > 0) Listener?.VideoSizeChanged(width, height);
        if (chain == 0 || chain == SwapChain) return;
        SwapChain = chain;
        SwapChainChanged(chain);
    }

    private void FileEnded(bool toTheEnd, int error, string problem)
    {
        // The file before this one.
        if (starting && !loaded && toTheEnd) return;
        loaded = false;
        starting = false;
        finished = toTheEnd ? current : null;
        if (toTheEnd) Listener?.Ended();
        // -13: it couldn't be opened at all, which is nearly always the network or the server.
        else Listener?.Failed(problem.Length > 0 ? problem : Describe(error), connection: error == -13);
        Tell();
    }

    private void Tell()
    {
        var playing = (loaded || starting) && !paused;
        var buffering = starting || loaded && (waitingForCache || seeking);
        if (buffering != saidBuffering) Listener?.BufferingChanged(saidBuffering = buffering);
        if (playing != saidPlaying) Listener?.PlayingChanged(saidPlaying = playing);
    }
}
