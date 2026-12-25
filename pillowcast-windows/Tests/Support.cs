using System.Collections.Concurrent;
using System.Diagnostics;
using Microsoft.Extensions.Time.Testing;

[assembly: CollectionBehavior(DisableTestParallelization = true)]

namespace Pillowcast.Tests;

public sealed class MemorySecrets : ISecretStore
{
    public readonly Dictionary<string, string> Values = [];
    public string? Read(string key) => Values.GetValueOrDefault(key);
    public void Write(string key, string value) => Values[key] = value;
    public void Delete(string key) => Values.Remove(key);
}

/// <summary>Stands in for the app's own thread: runs what's posted when the test says so.</summary>
public sealed class Pump : SynchronizationContext
{
    private readonly BlockingCollection<(SendOrPostCallback Work, object? State)> queue = [];
    public override void Post(SendOrPostCallback d, object? state) => queue.Add((d, state));
    public override void Send(SendOrPostCallback d, object? state) => throw new NotSupportedException();
    public void Run()
    {
        while (queue.TryTake(out var next)) next.Work(next.State);
    }
}

/// <summary>Settings start fresh for every test, and time only passes when told to.</summary>
public abstract class AppTest : IDisposable
{
    protected readonly string Folder = Directory.CreateTempSubdirectory("pillowcast-test").FullName;
    protected readonly FakeTimeProvider Clock = new(DateTimeOffset.UtcNow);
    protected readonly Pump Pump = new();

    protected AppTest()
    {
        SynchronizationContext.SetSynchronizationContext(Pump);
        Time.Provider = Clock;
        Idle.Note();
        Reload();
    }

    /// <summary>As after closing and reopening the app.</summary>
    protected void Reload()
    {
        Prefs.Flush();
        Prefs.Load(Folder);
        SleepJournal.Load();
        SleepStats.Load();
        SleepMix.Load();
    }

    /// <summary>Lets this much time pass for the app, while the server's answers arrive in real time.</summary>
    protected virtual void Pass(int milliseconds)
    {
        for (var left = milliseconds; left > 0; left -= 50)
        {
            Clock.Advance(TimeSpan.FromMilliseconds(Math.Min(50, left)));
            Pump.Run();
        }
    }

    protected virtual string Describe() => "";

    /// <summary>
    /// Gives up by the real clock only: the server answers in real time, and on a busy computer a minute of the app's
    /// time can go by before it does. <paramref name="step"/> is for waits of minutes.
    /// </summary>
    protected void Until(string what, Func<bool> done, int step = 50)
    {
        var real = Stopwatch.StartNew();
        while (!done() && real.Elapsed.TotalSeconds < 30)
        {
            Pass(step);
            Thread.Sleep(2);
        }
        if (!done()) Assert.Fail($"Timed out waiting for {what}.\n{Describe()}");
    }

    /// <summary>Runs something that waits for the server.</summary>
    protected T WaitFor<T>(Func<Task<T>> work)
    {
        var job = work();
        Until("an answer", () => job.IsCompleted);
        return job.GetAwaiter().GetResult();
    }

    protected void WaitFor(Func<Task> work) => WaitFor(async () =>
    {
        await work();
        return 0;
    });

    public virtual void Dispose()
    {
        SynchronizationContext.SetSynchronizationContext(null);
        Directory.Delete(Folder, true);
    }
}

/// <summary>Plays nothing, but says what a player would. Moves on with the clock while playing.</summary>
public sealed class FakeEngine : IEngine
{
    public IEngineListener? Listener { get; set; }
    public readonly List<Stream> Opened = [];
    public double Volume = 1, Rate = 1, Bedtime;
    public (int? Audio, Subtitle Subtitle)? Chosen;
    public bool Released, Playing;
    /// <summary>When false, a stream that's opened never starts, as when the server doesn't answer.</summary>
    public bool Answers = true;
    private double at;
    private long since;
    private bool buffering = true;

    public double Position => Playing && !buffering ? at + (Time.Ticks - since) / 1000.0 : at;

    private void Settle(Action action)
    {
        at = Position;
        since = Time.Ticks;
        action();
    }

    public void Open(Stream stream)
    {
        Opened.Add(stream);
        Settle(() => buffering = true);
        at = stream.Start;
        if (!Answers) return;
        Settle(() => (buffering, Playing) = (false, true));
        Listener?.DurationKnown(40);
        Listener?.BufferingChanged(false);
        Listener?.PlayingChanged(true);
    }

    public void Choose(int? audio, Subtitle subtitle) => Chosen = (audio, subtitle);

    public void Play()
    {
        Settle(() => Playing = true);
        Listener?.PlayingChanged(true);
    }

    public void Pause()
    {
        Settle(() => Playing = false);
        Listener?.PlayingChanged(false);
    }

    public void Seek(double seconds) => (at, since) = (seconds, Time.Ticks);

    /// <summary>The stream stops arriving. When <paramref name="silently"/>, the engine doesn't notice.</summary>
    public void Stall(bool silently = false)
    {
        Settle(() => buffering = true);
        if (!silently) Listener?.BufferingChanged(true);
    }

    public void End()
    {
        Settle(() => Playing = false);
        Listener?.Ended();
        Listener?.PlayingChanged(false);
    }

    public void SetSpeed(double speed) => Rate = speed;
    public void SetVolume(double volume) => Volume = volume;
    public void SetBedtimeLevel(double level) => Bedtime = level;
    public void Release() => Released = true;
}

/// <summary>With a stand-in Plex server to sign in to.</summary>
public abstract class PlexTest : AppTest
{
    protected readonly FakePlex Fake = new();
    protected readonly MemorySecrets Secrets = new();
    protected readonly List<string> Opened = [], Notices = [];
    protected FakeEngine Engine = new();
    protected AppModel App;
    protected PlayerController Player => App.Player!;

    protected PlexTest()
    {
        PlexIdentity.PlexTv = PlexIdentity.AppPlexTv = Fake.Base;
        App = NewApp();
    }

    protected AppModel NewApp()
    {
        var app = new AppModel(Secrets, () => Engine = new FakeEngine(), Opened.Add);
        app.Notice += Notices.Add;
        return app;
    }

    protected override string Describe() => $"{App.Phase} {App.Message}\n{string.Join('\n', Fake.Requests.TakeLast(12))}";

    protected void SignIn()
    {
        App.SignIn().Go();
        Until("signing in", () => App.Phase == Phase.Ready && App.Profiles.Count > 0);
    }

    public override void Dispose()
    {
        App.ClosePlayer();
        Fake.Dispose();
        base.Dispose();
    }
}
