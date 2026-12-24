using System.Runtime.CompilerServices;

namespace Pillowcast;

/// <summary>
/// Something with properties the screens show. An <see cref="Effect"/> that reads one runs again when it changes.
/// Used from one thread only: the one that draws the app.
/// </summary>
public abstract class Model
{
    private readonly Dictionary<string, HashSet<Effect>> readers = [];

    protected T Get<T>(T value, [CallerMemberName] string name = "")
    {
        Track(name);
        return value;
    }

    protected bool Set<T>(ref T field, T value, [CallerMemberName] string name = "")
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Changed(name);
        return true;
    }

    protected void Track(string name)
    {
        if (Effect.Current is not { } effect) return;
        if (!readers.TryGetValue(name, out var set)) readers[name] = set = [];
        set.Add(effect);
        effect.Sources.Add(set);
    }

    protected void Changed(string name)
    {
        if (readers.TryGetValue(name, out var set)) foreach (var effect in set.ToArray()) effect.Invalidate();
    }
}

/// <summary>A single value that can be watched.</summary>
public sealed class State<T>(T value) : Model
{
    public T Value { get => Get(field); set => Set(ref field, value); } = value;
}

/// <summary>
/// Runs its action now, and again whenever something it read has changed. Effects made while one runs belong to it:
/// they stop when it runs again or is disposed.
/// </summary>
public sealed class Effect : IDisposable
{
    private static readonly SortedSet<Effect> waiting = new(Comparer<Effect>.Create((a, b) => a.id.CompareTo(b.id)));
    private static long ids;
    private static bool scheduled;

    internal static Effect? Current { get; private set; }
    /// <summary>What new effects belong to. Not the same as <see cref="Current"/> inside <see cref="Untracked"/>.</summary>
    private static Effect? owner;

    internal readonly HashSet<HashSet<Effect>> Sources = [];
    private readonly long id = ++ids;
    private readonly Action action;
    private readonly List<Effect> children = [];
    private readonly List<Action> cleanups = [];
    private bool disposed;

    public Effect(Action action)
    {
        this.action = action;
        owner?.children.Add(this);
        Run();
    }

    /// <summary>An effect that belongs to nothing, for something that decides itself when it ends.</summary>
    public static Effect Root(Action action)
    {
        var (o, c) = (owner, Current);
        (owner, Current) = (null, null);
        try { return new Effect(() => Untracked(action)); }
        finally { (owner, Current) = (o, c); }
    }

    /// <summary>Runs before the effect this is called in runs again, or when it ends.</summary>
    public static void OnCleanup(Action cleanup) => owner?.cleanups.Add(cleanup);

    /// <summary>Reads without watching.</summary>
    public static void Untracked(Action read)
    {
        var c = Current;
        Current = null;
        try { read(); }
        finally { Current = c; }
    }

    public static T Untracked<T>(Func<T> read)
    {
        T result = default!;
        Untracked(() => { result = read(); });
        return result;
    }

    private void Run()
    {
        Clear();
        var (o, c) = (owner, Current);
        (owner, Current) = (this, this);
        try { action(); }
        finally { (owner, Current) = (o, c); }
    }

    private void Clear()
    {
        foreach (var child in children) child.Dispose();
        children.Clear();
        foreach (var source in Sources) source.Remove(this);
        Sources.Clear();
        var now = cleanups.ToArray();
        cleanups.Clear();
        foreach (var cleanup in now) cleanup();
    }

    internal void Invalidate()
    {
        if (disposed) return;
        waiting.Add(this);
        if (scheduled) return;
        scheduled = true;
        if (SynchronizationContext.Current is { } context) context.Post(_ => Flush(), null);
        else Flush();
    }

    /// <summary>Several changes in a row are drawn once. An effect comes before the ones that belong to it.</summary>
    public static void Flush()
    {
        try
        {
            for (var runs = 0; waiting.Min is { } next; runs++)
            {
                if (runs > 100_000) throw new InvalidOperationException("Effects keep changing what they read.");
                waiting.Remove(next);
                if (!next.disposed) next.Run();
            }
        }
        finally { scheduled = false; }
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        waiting.Remove(this);
        Clear();
    }
}

/// <summary>The clock and waiting. Tests replace it.</summary>
public static class Time
{
    public static TimeProvider Provider = TimeProvider.System;

    /// <summary>Milliseconds since some moment, the computer's sleep included.</summary>
    public static long Ticks => (long)Provider.GetElapsedTime(0, Provider.GetTimestamp()).TotalMilliseconds;

    /// <summary>Milliseconds since 1970.</summary>
    public static long Now => Provider.GetUtcNow().ToUnixTimeMilliseconds();

    public static Task Delay(double milliseconds, CancellationToken cancel = default) => Task.Delay(TimeSpan.FromMilliseconds(milliseconds), Provider, cancel);
}

public static class Async
{
    /// <summary>Runs <paramref name="work"/> for each at once; the ones that fail are left out.</summary>
    public static async Task<List<B>> Gather<A, B>(this IEnumerable<A> items, Func<A, Task<B>> work)
    {
        var found = await Task.WhenAll(items.Select(async item =>
        {
            try { return (ok: true, value: await work(item)); }
            catch (Exception e) when (e is not OutOfMemoryException) { return (ok: false, value: default(B)!); }
        }));
        return [.. found.Where(r => r.ok).Select(r => r.value)];
    }

    public static async Task<T?> OrNull<T>(this Task<T> work) where T : class
    {
        try { return await work; }
        catch (PlexException) { return null; }
    }

    /// <summary>For something that is only worth trying.</summary>
    public static async Task Quietly(this Task work)
    {
        try { await work; }
        catch (PlexException) { }
        catch (OperationCanceledException) { }
    }

    /// <summary>
    /// Starts work nobody waits for. Being cancelled is fine; anything else unexpected must not disappear, so it's
    /// thrown on the app's own thread.
    /// </summary>
    public static async void Go(this Task work)
    {
        try { await work; }
        catch (OperationCanceledException) { }
    }
}
