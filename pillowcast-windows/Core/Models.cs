using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Pillowcast;

/// <summary>A message for the person using the app. <see cref="Status"/> is the server's HTTP answer, if there was one.</summary>
public class PlexException(string message, int? status = null) : Exception(message)
{
    public int? Status => status;
}

/// <summary>Plex data, as the server and plex.tv send it (JSON). Numbers and booleans can arrive as text.</summary>
public static class Json
{
    public static string? Str(this JsonObject j, string key) => j[key] switch
    {
        JsonValue v => v.GetValueKind() == JsonValueKind.String ? v.GetValue<string>() : v.ToJsonString(),
        _ => null,
    };

    public static double? Double(this JsonObject j, string key) => j.Str(key) switch
    {
        "true" => 1,
        "false" => 0,
        { } s when double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) => d,
        _ => null,
    };

    public static int? Int(this JsonObject j, string key) => j.Double(key) is { } d && Math.Abs(d) < int.MaxValue ? (int)Math.Round(d) : null;
    public static long? Long(this JsonObject j, string key) =>
        j.Str(key) is { } s && long.TryParse(s, CultureInfo.InvariantCulture, out var n) ? n : j.Double(key) is { } d && Math.Abs(d) < 1e18 ? (long)d : null;
    public static bool Bool(this JsonObject j, string key) => j.Str(key) is { } s && (s == "true" || s.Equals("true", StringComparison.OrdinalIgnoreCase) || j.Double(key) is { } d && d != 0);
    public static IEnumerable<JsonObject> Objects(this JsonNode? node) => node switch
    {
        JsonArray a => a.OfType<JsonObject>(),
        // A single entry isn't always in a list.
        JsonObject o => [o],
        _ => [],
    };

    public static IEnumerable<JsonObject> List(this JsonObject j, string key) => j[key].Objects();

    public static JsonNode? Parse(string text)
    {
        try { return JsonNode.Parse(text); }
        catch (JsonException) { return null; }
    }
}

public record PlexPin(long Id, string Code, string? AuthToken)
{
    public PlexPin(JsonObject j) : this(j.Long("id") ?? 0, j.Str("code") ?? "", j.Str("authToken")) { }
}

public record PlexUser(string? Username, string? Title, string? Thumb)
{
    public PlexUser(JsonObject j) : this(j.Str("username"), j.Str("title"), j.Str("thumb")) { }
    public string DisplayName => Title ?? Username ?? "Plex user";
}

/// <summary>A profile in the account's Plex Home.</summary>
public record PlexHomeUser(long Id, string Uuid, string Title, string? Thumb, bool IsAdmin, bool IsProtected)
{
    public PlexHomeUser(JsonObject j) : this(
        j.Long("id") ?? 0, j.Str("uuid") ?? "", j.Str("title") ?? j.Str("friendlyName") ?? j.Str("username") ?? "Profile", j.Str("thumb"), j.Bool("admin"), j.Bool("protected")) { }
}

public record PlexConnection(string Uri, string Protocol, bool Local, bool Relay, bool IPv6)
{
    public PlexConnection(JsonObject j) : this(j.Str("uri") ?? "", j.Str("protocol") ?? "", j.Bool("local"), j.Bool("relay"), j.Bool("IPv6")) { }

    /// <summary>Lower is better: local HTTPS, local HTTP, remote, then Plex's slow relay.</summary>
    public int Rank => Relay ? 3 : Local ? (Protocol == "https" ? 0 : 1) : 2;
}

public record PlexResource(string Name, string Provides, string ClientIdentifier, string? AccessToken, bool Owned, List<PlexConnection> Connections)
{
    public PlexResource(JsonObject j) : this(
        j.Str("name") ?? "Plex Server", j.Str("provides") ?? "", j.Str("clientIdentifier") ?? "", j.Str("accessToken"), j.Bool("owned"),
        [.. j.List("connections").Select(c => new PlexConnection(c))]) { }

    public bool IsServer => Provides.Split(',').Contains("server");
}

public record PlexLibrary(string Key, string Title, string Type, string ServerID)
{
    public PlexLibrary(JsonObject j, string serverID) : this(j.Str("key") ?? "", j.Str("title") ?? "Library", j.Str("type") ?? "", serverID) { }
    public string Id => $"{ServerID}/{Key}";
    public bool IsVideo => Type is "movie" or "show";
}

public record PlexStream(int Id, int StreamType, string? Codec, string Label, string? Language, string? LanguageCode, string? Key, bool Selected, bool IsDefault, bool Forced)
{
    public PlexStream(JsonObject j) : this(
        j.Int("id") ?? 0, j.Int("streamType") ?? 0, j.Str("codec"),
        j.Str("extendedDisplayTitle") ?? j.Str("displayTitle") ?? j.Str("title") ?? j.Str("language") ?? $"Track {j.Int("id") ?? 0}",
        j.Str("language"), j.Str("languageCode"), j.Str("key"), j.Bool("selected"), j.Bool("default"), j.Bool("forced")) { }

    public bool IsAudio => StreamType == 2;
    public bool IsSubtitle => StreamType == 3;

    /// <summary>A subtitle file next to the video, rather than inside it.</summary>
    public bool IsExternal => !string.IsNullOrEmpty(Key);
}

/// <param name="File">Where the file is on the server. Only the server's owner is told.</param>
public record PlexPart(int Id, string? Key, string? File, string? Indexes, List<PlexStream> Streams)
{
    public PlexPart(JsonObject j) : this(j.Int("id") ?? 0, j.Str("key"), j.Str("file"), j.Str("indexes"), [.. j.List("Stream").Select(s => new PlexStream(s))]) { }
    public bool HasPreviewThumbnails => Indexes?.Contains("sd") ?? false;
    public List<PlexStream> AudioStreams => [.. Streams.Where(s => s.IsAudio)];
    public List<PlexStream> SubtitleStreams => [.. Streams.Where(s => s.IsSubtitle)];
}

public record PlexMedia(long? Duration, string? VideoCodec, string? VideoResolution, List<PlexPart> Parts)
{
    public PlexMedia(JsonObject j) : this(j.Long("duration"), j.Str("videoCodec"), j.Str("videoResolution"), [.. j.List("Part").Select(p => new PlexPart(p))]) { }
}

/// <summary>Where Plex detected an intro or the credits (needs Plex Pass on the server). Times in seconds.</summary>
public record PlexMarker(int Id, string Type, double Start, double End, bool IsFinal)
{
    public PlexMarker(JsonObject j) : this(
        j.Int("id") ?? j.Int("startTimeOffset") ?? 0, j.Str("type") ?? "", (j.Int("startTimeOffset") ?? 0) / 1000.0, (j.Int("endTimeOffset") ?? 0) / 1000.0, j.Bool("final")) { }

    public bool IsIntro => Type == "intro";
    public bool IsCredits => Type == "credits";
}

/// <summary>An actor and the character they play.</summary>
public record PlexRole(int? TagID, string Name, string? Character, string? Thumb)
{
    public PlexRole(JsonObject j) : this(j.Int("id"), j.Str("tag") ?? "", j.Str("role"), j.Str("thumb")) { }
}

/// <summary>One movie, show, season, episode, collection, playlist or extra ("Metadata" in Plex's API).</summary>
public record PlexItem
{
    public required string RatingKey { get; init; }
    public string Key { get; init; } = "";
    public required string Type { get; init; }
    public required string Title { get; init; }
    /// <summary>The server this item lives on (its machine identifier).</summary>
    public string ServerID { get; init; } = "";
    public string? Summary { get; init; }
    public string? Thumb { get; init; }
    public string? Art { get; init; }
    public string? ParentThumb { get; init; }
    public string? GrandparentThumb { get; init; }
    public string? GrandparentArt { get; init; }
    public string? ParentTitle { get; init; }
    public string? GrandparentTitle { get; init; }
    public string? GrandparentRatingKey { get; init; }
    public string? ContentRating { get; init; }
    public string? Subtype { get; init; }
    public string? Composite { get; init; }
    public string? Tagline { get; init; }
    public string? Studio { get; init; }
    public int? Year { get; init; }
    public int? Index { get; init; }
    public int? ParentIndex { get; init; }
    /// <summary>Milliseconds.</summary>
    public long? Duration { get; init; }
    public long? ViewOffset { get; init; }
    public int? ViewCount { get; init; }
    public int? LeafCount { get; init; }
    public int? ViewedLeafCount { get; init; }
    public int? ChildCount { get; init; }
    public int? ExtraType { get; init; }
    public long? LastViewedAt { get; init; }
    public int? LibrarySectionID { get; init; }
    public double? AudienceRating { get; init; }
    public List<string> Genres { get; init; } = [];
    public List<string> Directors { get; init; } = [];
    public List<string> Writers { get; init; } = [];
    public List<PlexRole> Roles { get; init; } = [];
    public List<PlexMedia> Media { get; init; } = [];
    public List<PlexMarker> Markers { get; init; } = [];

    public static PlexItem From(JsonObject j, string serverID = "")
    {
        List<string> Tags(string key) => [.. j.List(key).Select(t => t.Str("tag")).OfType<string>().Where(t => t.Length > 0)];
        return new PlexItem
        {
            RatingKey = j.Str("ratingKey") ?? "",
            Key = j.Str("key") ?? "",
            Type = j.Str("type") ?? "",
            Title = j.Str("title") ?? "",
            ServerID = serverID,
            Summary = j.Str("summary"),
            Thumb = j.Str("thumb"),
            Art = j.Str("art"),
            ParentThumb = j.Str("parentThumb"),
            GrandparentThumb = j.Str("grandparentThumb"),
            GrandparentArt = j.Str("grandparentArt"),
            ParentTitle = j.Str("parentTitle"),
            GrandparentTitle = j.Str("grandparentTitle"),
            GrandparentRatingKey = j.Str("grandparentRatingKey"),
            ContentRating = j.Str("contentRating"),
            Subtype = j.Str("subtype"),
            Composite = j.Str("composite"),
            Tagline = j.Str("tagline"),
            Studio = j.Str("studio"),
            Year = j.Int("year"),
            Index = j.Int("index"),
            ParentIndex = j.Int("parentIndex"),
            Duration = j.Long("duration"),
            ViewOffset = j.Long("viewOffset"),
            ViewCount = j.Int("viewCount"),
            LeafCount = j.Int("leafCount"),
            ViewedLeafCount = j.Int("viewedLeafCount"),
            ChildCount = j.Int("childCount"),
            ExtraType = j.Int("extraType"),
            LastViewedAt = j.Long("lastViewedAt"),
            LibrarySectionID = j.Int("librarySectionID"),
            AudienceRating = j.Double("audienceRating"),
            Genres = Tags("Genre"),
            Directors = Tags("Director"),
            Writers = Tags("Writer"),
            Roles = [.. j.List("Role").Select(r => new PlexRole(r)).Where(r => r.Name.Length > 0)],
            Media = [.. j.List("Media").Select(m => new PlexMedia(m))],
            Markers = [.. j.List("Marker").Select(m => new PlexMarker(m)).Where(m => (m.IsIntro || m.IsCredits) && m.End > m.Start).OrderBy(m => m.Start)],
        };
    }

    /// <summary>Unique across servers: two servers can use the same ratingKey.</summary>
    public string Id => $"{ServerID}/{RatingKey}";

    public bool IsPlayable => Type is "movie" or "episode" or "clip";
    public bool IsContainer => Type is "show" or "season";
    public bool IsCollection => Type == "collection";
    public bool IsPlaylist => Type == "playlist";
    public bool IsEpisode => Type == "episode";
    public bool IsTrailer => Subtype == "trailer" || ExtraType == 1;
    public PlexPart? Part => Media.FirstOrDefault()?.Parts.FirstOrDefault();
    public bool IsWatched => IsContainer ? LeafCount > 0 && ViewedLeafCount == LeafCount : ViewCount > 0;
    public int? UnwatchedCount => IsContainer && LeafCount - (ViewedLeafCount ?? 0) is { } n and > 0 ? n : null;

    /// <summary>Fraction watched, for items that were started but not finished.</summary>
    public double? Progress => ViewOffset is > 0 and { } offset && Duration is > 0 and { } total ? Math.Clamp((double)offset / total, 0, 1) : null;

    public string? EpisodeCode => IsEpisode ? $"S{ParentIndex ?? 0} · E{Index ?? 0}" : null;

    public string? PosterPath => Type switch
    {
        "episode" => GrandparentThumb ?? ParentThumb ?? Thumb,
        "season" => Thumb ?? ParentThumb,
        "playlist" => Composite ?? Thumb,
        _ => Thumb,
    };

    public string? LandscapePath => IsEpisode ? Thumb ?? Art ?? GrandparentArt : Art ?? Thumb;
    public string? BackdropPath => Art ?? GrandparentArt;

    public string CardTitle => Type switch
    {
        "episode" => GrandparentTitle ?? Title,
        "season" => ParentTitle ?? Title,
        _ => Title,
    };

    /// <summary>What a screen reader calls the card: one show's seasons and episodes have to sound different.</summary>
    public string CardName => Type is "season" or "episode" && CardTitle != Title ? $"{CardTitle}, {CardSubtitle}" : CardTitle;

    public string CardSubtitle => Type switch
    {
        "episode" => $"{EpisodeCode} — {Title}",
        "season" => Title,
        "show" => LeafCount is { } n ? Text.Plural(n, "episode") : $"{Year}",
        "collection" => ChildCount is { } n ? Text.Plural(n, "item") : "",
        "playlist" => LeafCount is { } n ? Text.Plural(n, "item") : "",
        "clip" => ExtraLabel,
        _ => $"{Year}",
    };

    public string ExtraLabel => (Subtype, ExtraType) switch
    {
        ("trailer", _) => "Trailer",
        ("behindTheScenes", _) => "Behind the Scenes",
        ("deletedScene", _) => "Deleted Scene",
        ("featurette", _) => "Featurette",
        ("interview", _) => "Interview",
        ("sceneOrSample" or "scene", _) => "Scene",
        ("short", _) => "Short",
        (_, 1) => "Trailer",
        (_, 2) => "Deleted Scene",
        (_, 3) => "Interview",
        (_, 5) => "Behind the Scenes",
        (_, 6) => "Scene",
        (_, 9) => "Featurette",
        (_, 10) => "Short",
        _ => "Extra",
    };

    public string? DurationText => Duration is { } ms ? Text.Duration(ms) : null;
    public string? RemainingText => ViewOffset is > 0 and { } offset && Duration > offset ? $"{Text.Duration(Duration.Value - offset)} left" : null;
}

public record PlexHub(string Title, string Identifier, List<PlexItem> Items, string ServerID, string ServerName)
{
    /// <summary>Current servers call it "home.continue"; older ones "home.ondeck" or "…continueWatching".</summary>
    public bool IsContinueWatching
    {
        get
        {
            var id = Identifier.ToLowerInvariant();
            return id.EndsWith(".continue") || id.Contains("continuewatching") || id.Contains("ondeck") || id.Contains("inprogress");
        }
    }

    public bool IsRecent => Identifier.Contains("recent", StringComparison.OrdinalIgnoreCase);
}

public static class Text
{
    public static string Plural(int n, string word) => $"{n} {word}{(n == 1 ? "" : "s")}";

    /// <summary>"1:02:03" or "2:03".</summary>
    public static string Time(double seconds)
    {
        var total = double.IsFinite(seconds) && seconds > 0 ? (long)Math.Floor(seconds) : 0;
        var (h, m, s) = (total / 3600, total % 3600 / 60, total % 60);
        return h > 0 ? $"{h}:{m:00}:{s:00}" : $"{m}:{s:00}";
    }

    /// <summary>"1 hr 5 min", "42 min".</summary>
    public static string Duration(long ms) => Minutes(Math.Max(1, (int)Math.Round(ms / 60000.0)));

    public static string Minutes(int minutes) =>
        minutes < 60 ? $"{minutes} min" : minutes % 60 == 0 ? $"{minutes / 60} hr" : $"{minutes / 60} hr {minutes % 60} min";

    public static string Join(string separator, params IEnumerable<string?> parts) => string.Join(separator, parts.Where(p => !string.IsNullOrEmpty(p)));
}
