using System.Net;

namespace Pillowcast;

/// <summary>What the player is asked to play.</summary>
public record PlayRequest(string RatingKey, string ServerID = "")
{
    public PlayRequest(PlexItem item, bool isPrivate = false) : this(item.RatingKey, item.ServerID) => IsPrivate = isPrivate;

    public bool Resume { get; init; } = true;
    /// <summary>Seconds; overrides the saved resume point.</summary>
    public double? StartAt { get; init; }
    public string? PlaylistKey { get; init; }
    public bool SleepMix { get; init; }
    /// <summary>Random episodes of this one show, one after another (a one-show Sleep Mix).</summary>
    public MixShow? ShuffleShow { get; init; }
    public bool IsPrivate { get; init; }
    public SleepCommand? Sleep { get; init; }
    /// <summary>Start with the screen dimmed and the sound playing (Go to Sleep).</summary>
    public bool StartDimmed { get; init; }

    public static PlayRequest Mix(int minutes) => new("sleep-mix") { Resume = false, SleepMix = true, IsPrivate = true, Sleep = Timer(minutes) };
    public static SleepCommand? Timer(int minutes) => minutes > 0 ? new SleepCommand.Minutes(minutes) : null;
}

/// <summary>
/// Go to Sleep: one click for bedtime. It plays the Sleep Mix, or else what you were last watching, with the sleep
/// timer from Settings and, if chosen there, the screen dimmed.
/// </summary>
public record GoToSleep(PlexItem? Item, int Minutes, bool Dims, int MixCount)
{
    public static readonly int[] TimerChoices = [0, .. SleepTimer.Presets];

    /// <summary>Null when there's nothing to start: an empty Sleep Mix and nothing in Continue Watching.</summary>
    public static GoToSleep? Plan(IEnumerable<PlexItem> continueWatching, int mixCount, int minutes, bool dims) =>
        mixCount > 0 ? new(null, minutes, dims, mixCount) : continueWatching.FirstOrDefault(i => i.IsPlayable) is { } item ? new(item, minutes, dims, 0) : null;

    public PlayRequest Request => (Item == null ? PlayRequest.Mix(Minutes) : new PlayRequest(Item) { Sleep = PlayRequest.Timer(Minutes) }) with { StartDimmed = Dims };

    /// <summary>"Your Sleep Mix (3 shows) · 60-minute sleep timer · screen dimmed"</summary>
    public string Summary => Text.Join(
        " · ",
        Item == null ? $"Your Sleep Mix ({Text.Plural(MixCount, "show")})"
        : Item is { IsEpisode: true, GrandparentTitle: { } show } ? $"{show} S{Item.ParentIndex ?? 0} E{Item.Index ?? 0}" : Item.Title,
        Minutes > 0 ? $"{Minutes}-minute sleep timer" : "no sleep timer",
        Dims ? "screen dimmed" : null);
}

/// <summary>A sleep timer setting, from the menus or from a link.</summary>
public abstract record SleepCommand
{
    public record Minutes(int Count) : SleepCommand;
    /// <summary>Stop when this video ends, after this many more episodes.</summary>
    public record AfterEpisodes(int More) : SleepCommand;
    public record Off : SleepCommand;

    public void Apply(SleepTimer timer)
    {
        switch (this)
        {
            case Minutes m: timer.Start(m.Count); break;
            case AfterEpisodes a: timer.StartEndOfItem(a.More); break;
            default: timer.Cancel(); break;
        }
    }

    public string Confirmation => this switch
    {
        Minutes m => $"Sleep timer set for {Text.Minutes(m.Count)}",
        AfterEpisodes { More: 0 } => "Stopping when this video ends",
        AfterEpisodes a => $"Stopping after {Text.Plural(a.More, "more episode")}",
        _ => "Sleep timer off",
    };
}

/// <summary>
/// pillowcast:// links, for shortcuts, scripts and other apps:
/// <code>
/// pillowcast://play?show=The%20Office          the next episode of a show
/// pillowcast://play?title=Arrival&amp;private=1    a movie, without touching watch history
/// pillowcast://play?show=Friends&amp;sleep=45      …with a 45-minute sleep timer
/// pillowcast://sleep?minutes=45                sleep timer on what's playing
/// pillowcast://sleep?episodes=2                finish this episode, play 2 more, then stop
/// pillowcast://sleep?off                       cancel the sleep timer
/// pillowcast://pause  ·  resume  ·  toggle
/// pillowcast://mix?sleep=60                    start the Sleep Mix
/// </code>
/// </summary>
public abstract record ShortcutLink
{
    public record Play(string Query, bool ShowsOnly, bool IsPrivate, SleepCommand? Sleep) : ShortcutLink;
    public record SetSleep(SleepCommand Command) : ShortcutLink;
    public record Mix(int? Minutes) : ShortcutLink;
    public record Pause : ShortcutLink;
    public record Resume : ShortcutLink;
    public record Toggle : ShortcutLink;

    public static ShortcutLink? Parse(string link)
    {
        const string scheme = "pillowcast:";
        if (!link.StartsWith(scheme, StringComparison.OrdinalIgnoreCase)) return null;
        // "pillowcast:pause" has no "//".
        var parts = link[scheme.Length..].Split('#')[0].Split('?', 2);
        Dictionary<string, string> query = [];
        foreach (var piece in parts.Length > 1 ? parts[1].Split('&', StringSplitOptions.RemoveEmptyEntries) : [])
        {
            var pair = piece.Split('=', 2);
            query[WebUtility.UrlDecode(pair[0]).ToLowerInvariant()] = pair.Length > 1 ? WebUtility.UrlDecode(pair[1]) : "";
        }
        string? Q(params string[] names) => names.Select(n => query.GetValueOrDefault(n)).FirstOrDefault(v => v != null);
        var sleep = SleepIn(query);
        switch (parts[0].Replace("/", "").ToLowerInvariant())
        {
            case "play" or "watch":
                var isPrivate = (Q("private") ?? "no").ToLowerInvariant() is "" or "1" or "true" or "yes";
                var show = Q("show") is { Length: > 0 } s ? s : null;
                var title = Q("title", "q") is { Length: > 0 } t ? t : null;
                return (show ?? title) is { } what ? new Play(what, show != null, isPrivate, sleep) : null;
            case "sleep" or "timer": return sleep == null ? null : new SetSleep(sleep);
            case "pause": return new Pause();
            case "resume": return new Resume();
            case "toggle" or "playpause" or "play-pause": return new Toggle();
            case "mix" or "sleepmix" or "sleep-mix": return new Mix(int.TryParse(Q("sleep", "minutes"), out var m) ? m : null);
            default: return null;
        }
    }

    private static SleepCommand? SleepIn(Dictionary<string, string> query)
    {
        if (query.ContainsKey("off") || query.ContainsKey("cancel")) return new SleepCommand.Off();
        if (int.TryParse(query.GetValueOrDefault("minutes") ?? query.GetValueOrDefault("sleep"), out var minutes))
            return minutes > 0 ? new SleepCommand.Minutes(Math.Min(minutes, 1440)) : new SleepCommand.Off();
        if (int.TryParse(query.GetValueOrDefault("episodes"), out var episodes)) return new SleepCommand.AfterEpisodes(Math.Clamp(episodes, 0, 20));
        return query.ContainsKey("end") ? new SleepCommand.AfterEpisodes(0) : null;
    }
}
