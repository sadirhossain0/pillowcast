using System.Buffers.Binary;

namespace Pillowcast;

// The player's rules that don't need a player, so they can be tested on their own. Times in milliseconds.

/// <summary>
/// When to try again after losing a stream, and when to give up. After waking from sleep the network can take a while
/// to come back, so one try isn't enough.
/// </summary>
public sealed class Recovery
{
    public const long Limit = 3 * 60_000;
    private static readonly int[] delays = [0, 2000, 4000, 8000, 15000];
    private long? ends, recoveredAt;
    private int attempts, opened;

    public bool IsActive => ends != null;

    /// <summary>How long to wait before the next try, or null once it has gone on for too long.</summary>
    public int? Next(long now)
    {
        if (ends == null)
        {
            // Lost again right after coming back: carry on counting, so it isn't opened over and over.
            if (recoveredAt is not { } at || now - at > 30_000) attempts = opened = 0;
            ends = now + Limit;
        }
        else if (now > ends)
        {
            Stop();
            return null;
        }
        return delays[Math.Min(attempts++, delays.Length - 1)];
    }

    /// <summary>
    /// Call when opening the stream again. True once the server has answered several times and it still doesn't play,
    /// so it's the file. Tries while the server was away say nothing about that.
    /// </summary>
    public bool OpenedInVain() => ++opened > 3;

    public void Recovered(long now)
    {
        ends = null;
        recoveredAt = now;
    }

    public void Stop()
    {
        ends = null;
        recoveredAt = null;
        attempts = opened = 0;
    }
}

/// <summary>Notices when a stream that should be playing has stopped arriving.</summary>
public sealed class StallWatch
{
    private long? since;
    public void Reset() => since = null;

    /// <summary>True once <paramref name="stalled"/> has held for 20 seconds; then it starts counting again.</summary>
    public bool Update(bool stalled, long now)
    {
        if (!stalled)
        {
            since = null;
            return false;
        }
        since ??= now;
        if (now - since < 20_000) return false;
        since = null;
        return true;
    }
}

public enum AutoSkip { None, Skip, ToMarkerEnd }

public static class Rules
{
    /// <summary>
    /// A dropped connection can look like the end of the video. Real ends come near the end; <paramref name="lastEarlyEnd"/>
    /// is where the stream last stopped early, as a file that stops twice in the same place really is that short. In seconds.
    /// </summary>
    public static bool EndedEarly(double position, double duration, double? lastEarlyEnd = null) =>
        duration > 0 && duration - position > Math.Max(15, duration * 0.02) && (lastEarlyEnd is not { } last || Math.Abs(position - last) >= 5);

    /// <summary>
    /// What to do on reaching an intro or credits by itself. Skipping credits can start the next episode, but only when
    /// it would have started anyway (autoplay, the Sleep Mix, or "after N episodes"); otherwise it skips to the end of
    /// the credits and stops there.
    /// </summary>
    public static AutoSkip AutoSkipAction(PlexMarker marker, bool skipIntros, bool skipCredits, bool skipGoesToNext, bool nextWouldPlay) =>
        marker.IsIntro ? (skipIntros ? AutoSkip.Skip : AutoSkip.None)
        : !marker.IsCredits || !skipCredits ? AutoSkip.None
        : skipGoesToNext && !nextWouldPlay ? AutoSkip.ToMarkerEnd
        : AutoSkip.Skip;
}

/// <summary>
/// Timeline preview thumbnails from the server's BIF file: a small JPEG every few seconds. Roku's format: a 64-byte
/// header, then (timestamp, offset) pairs, then the JPEGs.
/// </summary>
public sealed class PreviewThumbnails
{
    private static ReadOnlySpan<byte> Magic => [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A];
    private readonly byte[] data;
    private readonly List<(double Time, int Start, int End)> frames = [];

    private PreviewThumbnails(byte[] data) => this.data = data;

    public int Count => frames.Count;

    /// <summary>Which picture is shown at <paramref name="seconds"/> into the video.</summary>
    public int IndexAt(double seconds) => Math.Max(0, frames.FindLastIndex(f => f.Time <= seconds));
    public byte[] Jpeg(int index) => data[frames[index].Start..frames[index].End];

    public static PreviewThumbnails? Parse(byte[] data)
    {
        if (data.Length <= 72 || !data.AsSpan(0, 8).SequenceEqual(Magic)) return null;
        int Word(int at) => BinaryPrimitives.ReadInt32LittleEndian(data.AsSpan(at));
        var interval = Word(16) is not 0 and var i ? i : 1000;
        var found = new PreviewThumbnails(data);
        for (var n = 0; n < Word(12); n++)
        {
            var entry = 64 + n * 8;
            if (entry + 16 > data.Length) break;
            var (start, end) = (Word(entry + 4), Word(entry + 12));
            if (start < 0 || start >= end || end > data.Length) break;
            found.frames.Add(((double)Word(entry) * interval / 1000, start, end));
        }
        return found.Count == 0 ? null : found;
    }
}
