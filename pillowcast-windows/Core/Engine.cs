namespace Pillowcast;

/// <param name="Audio">Which of the file's audio tracks, from 0; null leaves it to the player.</param>
public record Stream(string Url, Dictionary<string, string> Headers, double Start, int? Audio, Subtitle Subtitle);

public abstract record Subtitle
{
    public record Off : Subtitle;
    /// <summary>The file's own subtitle track, counted from 0.</summary>
    public record Inside(int Index) : Subtitle;
    public record File(string Url) : Subtitle;
}

/// <summary>What shows the picture and plays the sound. Everything is called on, and answers on, the app's own thread.</summary>
public interface IEngine
{
    IEngineListener? Listener { get; set; }
    /// <summary>Seconds.</summary>
    double Position { get; }
    void Open(Stream stream);
    void Choose(int? audio, Subtitle subtitle);
    void Play();
    void Pause();
    void Seek(double seconds);
    void SetSpeed(double speed);
    /// <summary>0 to 1.</summary>
    void SetVolume(double volume);
    /// <summary>0 to 1: how dim and warm the picture is.</summary>
    void SetBedtimeLevel(double level);
    void Release();
}

public interface IEngineListener
{
    void PlayingChanged(bool playing);
    void BufferingChanged(bool buffering);
    void DurationKnown(double seconds);
    void VideoSizeChanged(int width, int height);
    void Ended();
    /// <param name="connection">The network rather than the file.</param>
    void Failed(string message, bool connection);
}

/// <summary>What only the computer itself can do. The app fills these in.</summary>
public static class Computer
{
    /// <summary>Seconds since the last key or mouse movement anywhere, where the system says.</summary>
    public static Func<double?> IdleSeconds = () => null;
    /// <summary>Keeps the screen on and the computer awake.</summary>
    public static Action<bool> KeepAwake = _ => { };
    public static Action TurnOffDisplay = () => { };
    public static Action Sleep = () => { };
}

/// <summary>The last time anyone touched the computer.</summary>
public static class Idle
{
    private static long last;
    public static void Note() => last = Time.Ticks;
    public static double Seconds => Math.Min((Time.Ticks - last) / 1000.0, Computer.IdleSeconds() ?? double.PositiveInfinity);
}
