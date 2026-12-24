using System.Globalization;
using System.Text.Json.Nodes;

namespace Pillowcast;

/// <summary>"Still watching?": after this long with no input, ask quietly, then fade out and pause.</summary>
public static class StillWatching
{
    public static readonly int[] Choices = [0, 30, 45, 60, 90, 120];
    /// <summary>How many seconds the question waits for an answer before pausing.</summary>
    public const double Grace = 60;
    public static int Minutes => Prefs.Int(Prefs.StillWatching);
    public static string Title(int minutes) => minutes == 0 ? "Never" : $"After {Text.Minutes(minutes)}";
}

/// <summary>What happens to episodes that played on while you were probably asleep.</summary>
public record SleptThroughMode(string Key, string Title)
{
    public static readonly SleptThroughMode Ask = new("ask", "Ask me afterwards");
    public static readonly SleptThroughMode KeepUnwatched = new("keepUnwatched", "Keep them unwatched");
    public static readonly SleptThroughMode Count = new("countAsWatched", "Count them as watched");
    public static readonly SleptThroughMode[] All = [Ask, KeepUnwatched, Count];
    public static SleptThroughMode Current => All.FirstOrDefault(m => m.Key == Prefs.String(Prefs.SleptThrough)) ?? Ask;
}

/// <summary>A video as the sleep journal remembers it.</summary>
/// <param name="WasWatched">It had been watched before tonight: a rewatch stays watched.</param>
public record JournalItem(string ServerID, string RatingKey, string Title, string? ShowKey = null, int? Season = null, int? Episode = null, bool WasWatched = false)
{
    public JournalItem(PlexItem i) : this(
        i.ServerID, i.RatingKey, i.CardTitle, i.GrandparentRatingKey, i.IsEpisode ? i.ParentIndex : null, i.IsEpisode ? i.Index : null, i.IsWatched) { }

    public JournalItem(JsonObject j) : this(
        j.Str("serverID") ?? "", j.Str("ratingKey") ?? "", j.Str("title") ?? "", j.Str("showKey"), j.Int("season"), j.Int("episode"), j.Bool("wasWatched")) { }

    public string Id => $"{ServerID}/{RatingKey}";
    public string? Code => Episode == null ? null : Season == null ? $"E{Episode}" : $"S{Season} E{Episode}";

    public JsonObject ToJson() => new()
    {
        ["serverID"] = ServerID, ["ratingKey"] = RatingKey, ["title"] = Title, ["showKey"] = ShowKey, ["season"] = Season, ["episode"] = Episode, ["wasWatched"] = WasWatched,
    };
}

/// <summary>One night: where you were last awake, and what played after that.</summary>
/// <param name="Position">Seconds into <paramref name="Item"/> when you last touched the computer.</param>
/// <param name="ItemFinished"><paramref name="Item"/> played on to its end after you dozed off.</param>
public record DozeRecord(string Id, long Date, JournalItem Item, double Position, bool ItemFinished, List<JournalItem> SleptThrough, bool Answered = false, bool BannerDismissed = false)
{
    public static DozeRecord? From(JsonObject j) => j["item"] is not JsonObject item ? null : new(
        j.Str("id") ?? "", j.Long("date") ?? OldDate(j.Str("date")) ?? Time.Now, new JournalItem(item), j.Double("position") ?? 0, j.Bool("itemFinished"),
        [.. j.List("sleptThrough").Select(s => new JournalItem(s))], j.Bool("answered"), j.Bool("bannerDismissed"));

    /// <summary>The app before this one wrote dates as local text.</summary>
    private static long? OldDate(string? text) =>
        DateTime.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var d) ? new DateTimeOffset(d).ToUnixTimeMilliseconds() : null;

    public JsonObject ToJson() => new()
    {
        ["id"] = Id, ["date"] = Date, ["item"] = Item.ToJson(), ["position"] = Position, ["itemFinished"] = ItemFinished,
        ["sleptThrough"] = new JsonArray([.. SleptThrough.Select(s => s.ToJson())]), ["answered"] = Answered, ["bannerDismissed"] = BannerDismissed,
    };

    public bool NeedsAnswer => SleptThrough.Count > 0 && !Answered && SleptThroughMode.Current != SleptThroughMode.Count;

    /// <summary>"episodes 4–6", "episode 4", or "the next 2 videos".</summary>
    public string SleptSummary
    {
        get
        {
            var numbers = SleptThrough.Select(s => s.Episode).OfType<int>().ToList();
            var oneSeason = SleptThrough.DistinctBy(s => (s.Title, s.Season)).Count() == 1;
            if (!oneSeason || numbers.Count != SleptThrough.Count) return SleptThrough.Count == 1 ? "the next video" : $"the next {SleptThrough.Count} videos";
            if (numbers.Count == 1) return $"episode {numbers[0]}";
            var consecutive = numbers.Index().All(n => n.Item == numbers[0] + n.Index);
            return consecutive ? $"episodes {numbers[0]}–{numbers[^1]}" : $"episodes {string.Join(", ", numbers)}";
        }
    }

    /// <summary>"last night", "earlier tonight", "yesterday", "on Tuesday".</summary>
    public string WhenText(long? now = null)
    {
        var then = DateTimeOffset.FromUnixTimeMilliseconds(Date).LocalDateTime;
        var days = (DateTimeOffset.FromUnixTimeMilliseconds(now ?? Time.Now).LocalDateTime.Date - then.Date).Days;
        return days switch
        {
            0 => then.Hour < 6 ? "last night" : then.Hour >= 18 ? "earlier tonight" : "earlier today",
            1 => then.Hour >= 18 ? "last night" : "yesterday",
            _ => $"on {then.DayOfWeek}",
        };
    }
}

/// <summary>A list kept with the settings.</summary>
public abstract class SavedList : Model
{
    protected static IEnumerable<JsonObject> Saved(string key) => Json.Parse(Prefs.String(key) is { Length: > 0 } s ? s : "[]").Objects();
    protected static void Save(string key, IEnumerable<JsonNode?> items) => Prefs.Set(key, new JsonArray([.. items]).ToJsonString());
}

/// <summary>Remembers the nights you dozed off, so Pillowcast can offer to pick up from there.</summary>
public sealed class SleepJournal : SavedList
{
    public static SleepJournal Shared { get; private set; } = new();
    private const string Key = "sleepJournal";
    private const long Day = 24 * 3600_000L;

    public List<DozeRecord> Records { get => Get(field); private set => Set(ref field, value); } = [];

    public static void Load() => Shared = new() { Records = [.. Saved(Key).Select(DozeRecord.From).OfType<DozeRecord>().Where(r => Time.Now - r.Date < 14 * Day)] };

    /// <summary>The latest night, for the home screen, until it's dismissed or three days old.</summary>
    public DozeRecord? BannerRecord => Records.FirstOrDefault() is { BannerDismissed: false } r && Time.Now - r.Date < 3 * Day ? r : null;

    /// <summary>A doze in this video or, for a show, in one of its episodes.</summary>
    public DozeRecord? RecordFor(PlexItem item) =>
        Records.FirstOrDefault(r => r.Item.ServerID == item.ServerID && (r.Item.RatingKey == item.RatingKey || item.Type == "show" && r.Item.ShowKey == item.RatingKey));

    public DozeRecord? Find(string id) => Records.FirstOrDefault(r => r.Id == id);
    public void Add(DozeRecord record) => Keep(Records.Where(r => r.Item.Id != record.Item.Id).Prepend(record).Take(12));
    public void Update(string id, Func<DozeRecord, DozeRecord> change) => Keep(Records.Select(r => r.Id == id ? change(r) : r));
    public void Remove(string id) => Keep(Records.Where(r => r.Id != id));

    private void Keep(IEnumerable<DozeRecord> records)
    {
        Records = [.. records];
        Save(Key, Records.Select(r => r.ToJson()));
    }

    /// <summary>
    /// Undoes what playing on while you slept did to your watch history: videos you hadn't seen before go back to
    /// unwatched, and the one you dozed off in resumes where you were last awake.
    /// </summary>
    public async Task KeepUnwatched(DozeRecord record, Func<string, PlexServer?> server)
    {
        foreach (var slept in record.SleptThrough.Where(s => !s.WasWatched)) if (server(slept.ServerID) is { } s) await s.SetWatched(slept.RatingKey, false).Quietly();
        if (server(record.Item.ServerID) is { } home)
        {
            if (record.ItemFinished && !record.Item.WasWatched) await home.SetWatched(record.Item.RatingKey, false).Quietly();
            await home.SetProgress(record.Item.RatingKey, record.Position).Quietly();
        }
        Update(record.Id, r => r with { Answered = true });
    }
}

/// <summary>
/// How long it takes you to fall asleep: from starting to watch (or setting a sleep timer) to the last time you
/// touched the computer, on nights the sleep timer ended with nobody around. Kept on this computer only.
/// </summary>
public sealed class SleepStats : SavedList
{
    public record Night(long Date, double Minutes);

    public static SleepStats Shared { get; private set; } = new();
    private const string Key = "sleepStats";

    /// <summary>Nights needed before saying anything.</summary>
    public const int Enough = 5;

    /// <summary>Newest first.</summary>
    public List<Night> Nights { get => Get(field); private set => Set(ref field, value); } = [];

    public static void Load() => Shared = new() { Nights = [.. Saved(Key).Where(n => n.Long("d") != null && n.Double("m") != null).Select(n => new Night(n.Long("d")!.Value, n.Double("m")!.Value))] };

    /// <summary>One a night: falling asleep again within 10 hours replaces the earlier one.</summary>
    public void Note(long start, long lastActive)
    {
        var minutes = (lastActive - start) / 60_000.0;
        if (minutes is < 1 or > 6 * 60) return;
        Keep(Nights.Skip(Nights.Count > 0 && lastActive - Nights[0].Date < 10 * 3600_000L ? 1 : 0).Prepend(new Night(lastActive, minutes)).Take(60));
    }

    public void Clear() => Keep([]);

    private void Keep(IEnumerable<Night> nights)
    {
        Nights = [.. nights];
        Save(Key, Nights.Select(n => new JsonObject { ["d"] = n.Date, ["m"] = n.Minutes }));
    }

    private List<double> Recent => [.. Nights.Take(30).Select(n => n.Minutes)];

    /// <summary>The middle of your last 30 nights, in whole minutes; null until there are <see cref="Enough"/>.</summary>
    public int? TypicalMinutes => Typical(Recent);
    public int? SuggestedTimer => Suggest(Recent);

    public static int? Typical(IReadOnlyCollection<double> minutes)
    {
        if (minutes.Count < Enough) return null;
        var sorted = minutes.Order().ToList();
        var mid = sorted.Count / 2;
        return (int)Math.Round(sorted.Count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2);
    }

    /// <summary>The shortest timer choice that runs at least 10 minutes past when you'd fallen asleep on four nights in five.</summary>
    public static int? Suggest(IReadOnlyCollection<double> minutes)
    {
        if (minutes.Count < Enough) return null;
        var p80 = minutes.Order().ElementAt((int)Math.Round((minutes.Count - 1) * 0.8));
        return SleepTimer.Presets.Where(c => c >= p80 + 10).DefaultIfEmpty(SleepTimer.Presets[^1]).First();
    }

    /// <summary>"You usually drift off about 24 minutes in."</summary>
    public string? Sentence => TypicalMinutes is >= 1 and { } m ? $"You usually drift off about {(m < 60 ? $"{m} minutes" : Text.Minutes(m))} in." : null;
}

public record MixShow(string ServerID, string RatingKey, string Title, string? Thumb)
{
    public MixShow(JsonObject j) : this(j.Str("serverID") ?? "", j.Str("ratingKey") ?? "", j.Str("title") ?? "", j.Str("thumb")) { }
    public MixShow(PlexItem item) : this(item.ServerID, item.RatingKey, item.Title, item.Thumb) { }
    public string Id => $"{ServerID}/{RatingKey}";
    public JsonObject ToJson() => new() { ["serverID"] = ServerID, ["ratingKey"] = RatingKey, ["title"] = Title, ["thumb"] = Thumb };
}

/// <summary>Comfort shows to fall asleep to: random episodes, played privately.</summary>
public sealed class SleepMix : SavedList
{
    public static SleepMix Shared { get; private set; } = new();
    private const string Key = "sleepMixShows";
    private const string BlockedKey = "sleepMixBlocked";

    public List<MixShow> Shows { get => Get(field); private set => Set(ref field, value); } = [];
    /// <summary>Episodes (by id) the mix never plays.</summary>
    public HashSet<string> Blocked { get => Get(field); private set => Set(ref field, value); } = [];

    public static void Load() => Shared = new()
    {
        Shows = [.. Saved(Key).Select(s => new MixShow(s))],
        Blocked = [.. (Json.Parse(Prefs.String(BlockedKey) is { Length: > 0 } b ? b : "[]") as JsonArray ?? []).Select(n => $"{n}")],
    };

    public bool Contains(PlexItem item) => Shows.Any(s => s.Id == item.Id);

    public void Toggle(PlexItem item)
    {
        if (item.Type == "show") Keep(Contains(item) ? Shows.Where(s => s.Id != item.Id) : Shows.Append(new MixShow(item)));
    }

    public void Remove(MixShow show) => Keep(Shows.Where(s => s.Id != show.Id));

    private void Keep(IEnumerable<MixShow> shows)
    {
        Shows = [.. shows];
        Save(Key, Shows.Select(s => s.ToJson()));
    }

    public void Block(PlexItem episode) => KeepBlocked([.. Blocked, episode.Id]);
    public void ClearBlocked() => KeepBlocked([]);
    private void KeepBlocked(HashSet<string> ids)
    {
        Blocked = ids;
        Save(BlockedKey, ids.Select(i => JsonValue.Create(i)));
    }

    /// <summary>
    /// The episodes of one show the mix may pick from: never a blocked one or the one playing, only watched ones when
    /// <paramref name="watchedOnly"/> (unless none are), and not a recent pick while others remain.
    /// </summary>
    public static List<PlexItem> Pool(IEnumerable<PlexItem> episodes, string? current = null, IEnumerable<string>? recent = null, HashSet<string>? blocked = null, bool watchedOnly = false)
    {
        List<PlexItem> candidates = [.. episodes.Where(e => e.Id != current && blocked?.Contains(e.Id) != true)];
        if (watchedOnly && candidates.Any(e => e.IsWatched)) candidates.RemoveAll(e => !e.IsWatched);
        List<PlexItem> fresh = [.. candidates.Where(e => recent?.Contains(e.Id) != true)];
        return fresh.Count > 0 ? fresh : candidates;
    }
}
