using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Pillowcast.Tests;

/// <summary>
/// A stand-in for plex.tv and one Plex Media Server, so tests can sign in, browse and play without a Plex account.
/// It serves both from one local port.
/// <code>
/// Library:
///   Movies (section 1): "Moonlight Drive" (100), "The Quiet Harbor" (101)
///   TV Shows (section 2): "Sleepy Hollow Lane" (200), season 1 (201), episodes 211–213
///   Playlist "Wind Down" (300)
/// </code>
/// Every video is the same 40-second clip. Episode 211 has an intro at 2–8 s and credits from 34 s.
/// </summary>
public sealed class FakePlex : IDisposable
{
    public const string Machine = "fake-server-1", Name = "Bedroom Server", Account = "account-token", Kids = "kids-token";

    private static byte[] File(string name)
    {
        using var stream = typeof(FakePlex).Assembly.GetManifestResourceStream(name)!;
        var data = new byte[stream.Length];
        stream.ReadExactly(data);
        return data;
    }

    private static readonly byte[] video = File("sample.mp4"), poster = File("sample.png");
    private readonly MiniServer server;

    public FakePlex() => server = new(Answer);
    public string Base => server.Base;
    public void Dispose() => server.Dispose();

    /// <summary>The PIN is approved on this many checks.</summary>
    public int ApproveOnCheck = 1;
    private int pinChecks;

    private readonly ConcurrentQueue<string> requests = [];
    private readonly ConcurrentQueue<Dictionary<string, string>> timelines = [];
    private readonly ConcurrentQueue<string> scrobbled = [], unscrobbled = [];

    /// <summary>Every request, as "METHOD /path?query".</summary>
    public string[] Requests => [.. requests];
    public Dictionary<string, string>[] Timelines => [.. timelines];
    public string[] Scrobbled => [.. scrobbled];
    public string[] Unscrobbled => [.. unscrobbled];

    /// <summary>By ratingKey.</summary>
    public readonly ConcurrentDictionary<string, bool> Watched = [];
    public readonly ConcurrentDictionary<string, long> Offsets = new() { ["212"] = 12000 };
    public readonly ConcurrentDictionary<string, string> Settings = new()
    {
        ["FriendlyName"] = Name, ["allowMediaDeletion"] = "true", ["ScannerLowPriority"] = "false", ["TranscoderQuality"] = "0",
    };
    private readonly ConcurrentDictionary<string, (string Title, string Summary)> edits = [];
    private readonly ConcurrentDictionary<string, bool> deleted = [];

    /// <summary>Set to have the media server refuse everything, as if it were asleep.</summary>
    public volatile bool Asleep;

    /// <summary>What to show for a picture, by its path; screenshots replace it with real artwork.</summary>
    public Func<string, byte[]> Picture = _ => poster;

    public int Count(string text) => requests.Count(r => r.Contains(text));

    // Data

    private static JsonObject Obj(params (string, JsonNode?)[] pairs) => new(pairs.Where(p => p.Item2 != null).Select(p => new KeyValuePair<string, JsonNode?>(p.Item1, p.Item2)));
    private static JsonArray Arr(params IEnumerable<JsonNode> items) => [.. items];

    private static JsonArray Media(string rk) => Arr(Obj(
        ("duration", 40000), ("container", "mp4"), ("videoCodec", "h264"), ("audioCodec", "aac"), ("videoResolution", "sd"),
        ("Part", Arr(Obj(
            ("id", int.Parse(rk) * 10), ("key", $"/library/parts/{rk}0/file.mp4"), ("file", $"/media/{rk}.mp4"), ("container", "mp4"), ("duration", 40000),
            ("Stream", Arr(
                Obj(("id", 1), ("streamType", 1), ("codec", "h264"), ("displayTitle", "160p (H.264)")),
                Obj(("id", 2), ("streamType", 2), ("codec", "aac"), ("displayTitle", "English (AAC Mono)"), ("selected", true)),
                Obj(("id", 3), ("streamType", 3), ("codec", "srt"), ("displayTitle", "English (SRT)"), ("key", "/library/streams/3")))))))));

    private JsonNode? Seen(string rk) => Watched.ContainsKey(rk) ? 1 : null;
    private JsonNode? Offset(string rk) => Offsets.TryGetValue(rk, out var o) ? o : null;

    private JsonObject Movie(string rk, string title, int year, string summary) => Obj(
        ("ratingKey", rk), ("key", $"/library/metadata/{rk}"), ("type", "movie"), ("title", title), ("year", year), ("summary", summary),
        ("thumb", $"/library/metadata/{rk}/thumb/1"), ("art", $"/library/metadata/{rk}/art/1"), ("duration", 40000), ("contentRating", "PG"),
        ("librarySectionID", 1), ("Genre", Arr(Obj(("tag", "Drama")))), ("Role", Arr(Obj(("id", 501), ("tag", "Ada Lune"), ("role", "The Driver")))),
        ("Director", Arr(Obj(("tag", "Sam Night")))), ("viewCount", Seen(rk)), ("viewOffset", Offset(rk)), ("Media", Media(rk)));

    private JsonObject[] Movies => [Movie("100", "Moonlight Drive", 2021, "A slow drive through a sleeping city."), Movie("101", "The Quiet Harbor", 2019, "Boats, fog and not much else.")];
    private int SeenEpisodes => new[] { "211", "212", "213" }.Count(Watched.ContainsKey);

    private JsonObject Show => Obj(
        ("ratingKey", "200"), ("key", "/library/metadata/200/children"), ("type", "show"), ("title", "Sleepy Hollow Lane"), ("year", 2024),
        ("summary", "A gentle show about a very quiet street."), ("thumb", "/library/metadata/200/thumb/1"), ("art", "/library/metadata/200/art/1"),
        ("leafCount", 3), ("viewedLeafCount", SeenEpisodes), ("childCount", 1), ("librarySectionID", 2));

    private JsonObject Season => Obj(
        ("ratingKey", "201"), ("key", "/library/metadata/201/children"), ("parentRatingKey", "200"), ("type", "season"), ("title", "Season 1"),
        ("parentTitle", "Sleepy Hollow Lane"), ("index", 1), ("thumb", "/library/metadata/201/thumb/1"), ("leafCount", 3), ("viewedLeafCount", SeenEpisodes));

    private JsonObject Episode(int n)
    {
        var rk = $"{210 + n}";
        return Obj(
            ("ratingKey", rk), ("key", $"/library/metadata/{rk}"), ("parentRatingKey", "201"), ("grandparentRatingKey", "200"), ("type", "episode"),
            ("title", new[] { "The Porch Light", "Crickets", "Last Bus Home" }[n - 1]), ("grandparentTitle", "Sleepy Hollow Lane"),
            ("parentTitle", "Season 1"), ("index", n), ("parentIndex", 1), ("librarySectionID", 2), ("summary", $"Episode {n}."),
            ("thumb", $"/library/metadata/{rk}/thumb/1"), ("grandparentThumb", "/library/metadata/200/thumb/1"),
            ("grandparentArt", "/library/metadata/200/art/1"), ("duration", 40000), ("viewCount", Seen(rk)), ("viewOffset", Offset(rk)),
            ("Marker", n != 1 ? null : Arr(
                Obj(("id", 1), ("type", "intro"), ("startTimeOffset", 2000), ("endTimeOffset", 8000)),
                Obj(("id", 2), ("type", "credits"), ("startTimeOffset", 34000), ("endTimeOffset", 40000), ("final", true)))),
            ("Media", Media(rk)));
    }

    private JsonObject[] Episodes => [Episode(1), Episode(2), Episode(3)];
    private static JsonObject Playlist => Obj(
        ("ratingKey", "300"), ("key", "/playlists/300/items"), ("type", "playlist"), ("title", "Wind Down"), ("playlistType", "video"), ("leafCount", 2), ("composite", "/playlists/300/composite/1"));

    private static string Text(JsonObject o, string key) => $"{o[key]}";
    private JsonObject? Metadata(string rk) => new[] { Show, Season, Playlist }.Concat(Movies).Concat(Episodes).FirstOrDefault(i => Text(i, "ratingKey") == rk);

    // Serving

    private static Response Ok(JsonNode body) => new(body.ToJsonString());
    private static Response Container(params (string, JsonNode?)[] pairs) => Ok(Obj(("MediaContainer", Obj(pairs))));

    private Response Items(params IEnumerable<JsonObject> all)
    {
        var left = all.Where(i => !deleted.ContainsKey(Text(i, "ratingKey"))).ToList();
        foreach (var item in left) if (edits.TryGetValue(Text(item, "ratingKey"), out var edit)) (item["title"], item["summary"]) = (edit.Title, edit.Summary);
        return Container(("size", left.Count), ("totalSize", left.Count), ("Metadata", Arr(left)));
    }

    private Response Answer(Request r)
    {
        requests.Enqueue($"{r.Method} {r.Path}{(r.RawQuery.Length > 0 ? $"?{r.RawQuery}" : "")}");
        var token = r.Headers.GetValueOrDefault("X-Plex-Token") ?? r.Q("X-Plex-Token");
        return PlexTv(r, token) ?? (Asleep ? Response.Empty(503) : token is not (Account or Kids) ? Response.Empty(401) : MediaServer(r));
    }

    private Response? PlexTv(Request r, string? token)
    {
        switch (r.Path)
        {
            case "/api/v2/pins":
                pinChecks = 0;
                return Ok(Obj(("id", 4242), ("code", r.Q("strong") == "true" ? "longstrongcode" : "ZZZZ")));
            case "/api/v2/pins/4242": return Ok(Obj(("id", 4242), ("code", "ZZZZ"), ("authToken", ++pinChecks >= ApproveOnCheck ? Account : null)));
            case "/auth": return Response.Empty();
        }
        if (!r.Path.StartsWith("/api/")) return null;
        if (token is not (Account or Kids)) return Response.Empty(401);
        return r.Path switch
        {
            "/api/v2/user" => Ok(Obj(("username", "sleeper"), ("title", token == Kids ? "Kids" : "Test Sleeper"), ("uuid", "u-1"))),
            "/api/v2/resources" => Ok(Arr(
                Obj(
                    ("name", Name), ("provides", "server"), ("clientIdentifier", Machine), ("accessToken", token), ("owned", true),
                    ("connections", Arr(Obj(("uri", Base), ("protocol", "http"), ("local", true), ("relay", false), ("IPv6", false))))),
                Obj(("name", "Living Room TV"), ("provides", "player"), ("clientIdentifier", "tv-1"), ("connections", Arr())))),
            "/api/v2/home/users" => Ok(Obj(("users", Arr(
                Obj(("id", 1), ("uuid", "u-1"), ("title", "Test Sleeper"), ("admin", true), ("protected", false)),
                Obj(("id", 2), ("uuid", "u-kids"), ("title", "Kids"), ("admin", false), ("protected", true)))))),
            "/api/v2/home/users/u-kids/switch" => r.Q("pin") == "1234" ? Ok(Obj(("authToken", Kids))) : Response.Empty(403),
            "/api/v2/home/users/u-1/switch" => Ok(Obj(("authToken", Account))),
            _ => Response.Empty(404),
        };
    }

    private Response MediaServer(Request r)
    {
        var (path, method) = (r.Path, r.Method);
        var item = Regex.Match(path, @"^/(?:library/metadata|playlists)/(\d+)(/.*)?$");
        var (rk, sub) = (item.Groups[1].Value, item.Groups[2].Value);
        bool Is(string pattern) => Regex.IsMatch(path, $"^{pattern}$");
        switch (path)
        {
            case "/identity": return Container(("machineIdentifier", Machine));
            case "/library/sections":
                return Container(("Directory", Arr(
                    Obj(("key", "1"), ("title", "Movies"), ("type", "movie")), Obj(("key", "2"), ("title", "TV Shows"), ("type", "show")), Obj(("key", "3"), ("title", "Music"), ("type", "artist")))));
            case "/hubs":
                return Container(("Hub", Arr(
                    Obj(("title", "Continue Watching"), ("hubIdentifier", "home.continue"), ("Metadata", Arr(Offsets.Keys.Select(Metadata).OfType<JsonObject>()))),
                    Obj(("title", "Recently Added Movies"), ("hubIdentifier", "home.movies.recent"), ("Metadata", Arr(Movies))),
                    Obj(("title", "Recently Added TV"), ("hubIdentifier", "home.television.recent"), ("Metadata", Arr(Show))))));
            case "/hubs/search":
                var hits = Movies.Append(Show).Concat(Episodes).Where(i => Text(i, "title").Contains(r.Q("query") ?? "", StringComparison.OrdinalIgnoreCase));
                return Container(("Hub", Arr(Obj(("title", "Results"), ("hubIdentifier", "search"), ("Metadata", Arr(hits))))));
            case "/playlists": return Items(Playlist);
            case "/playlists/300/items": return Items(Movies[0], Episode(3));
            // Managing the server
            case "/:/prefs" when method == "PUT":
                foreach (var (name, value) in r.Query) if (Settings.ContainsKey(name)) Settings[name] = value;
                return Response.Empty();
            case "/:/prefs": return Container(("Setting", Arr(ServerSettings())));
            case "/status/sessions":
                return Container(("Metadata", Arr(Obj(
                    ("sessionKey", "7"), ("title", "Crickets"), ("grandparentTitle", "Sleepy Hollow Lane"), ("User", Obj(("title", "Robin"))),
                    ("Player", Obj(("title", "Bedroom TV"), ("state", "paused"))), ("Session", Obj(("id", "abc")))))));
            case "/status/sessions/terminate": return Response.Empty();
            case "/:/timeline":
                timelines.Enqueue(r.Query);
                if (long.TryParse(r.Q("time"), out var time)) Offsets[r.Q("ratingKey")!] = time;
                return Response.Empty();
            case "/:/scrobble":
                scrobbled.Enqueue(r.Q("key")!);
                Watched[r.Q("key")!] = true;
                Offsets.TryRemove(r.Q("key")!, out _);
                return Response.Empty();
            case "/:/unscrobble":
                unscrobbled.Enqueue(r.Q("key")!);
                Watched.TryRemove(r.Q("key")!, out _);
                return Response.Empty();
            case "/library/streams/3": return new Response("1\n00:00:00,000 --> 00:00:40,000\nCrickets chirp.\n");
        }
        if (Is(@"/library/sections/\d+/all"))
        {
            if (method == "PUT")
            {
                edits[r.Q("id")!] = (r.Q("title.value")!, r.Q("summary.value")!);
                return Response.Empty();
            }
            JsonObject[] all = path.Contains("/2/") ? [Show] : Movies;
            if (r.Q("sort") == "viewCount:desc") foreach (var (i, m) in all.Index()) m["viewCount"] = 9 - i;
            return Items(r.Q("actor") is null or "501" ? all : []);
        }
        if (Is(@"/library/sections/\d+/(refresh|emptyTrash)")) return Response.Empty();
        if (path.EndsWith("/collections")) return Items();
        if (path == "/photo/:/transcode" || Regex.IsMatch(sub, "/(thumb|art|composite)/")) return new Response(200, Picture(r.Q("url") ?? path), "image/png");
        if (item.Success)
        {
            switch (method)
            {
                case "PUT":
                    if (sub.Length == 0) edits[rk] = (r.Q("title") ?? "", r.Q("summary") ?? "");
                    return Response.Empty();
                case "DELETE":
                    if (Settings["allowMediaDeletion"] != "true") return Response.Empty(403);
                    deleted[rk] = true;
                    return Response.Empty();
            }
            return sub switch
            {
                "/children" => Items(rk == "200" ? [Season] : rk == "201" ? Episodes : []),
                "/allLeaves" => Items(rk is "200" or "201" ? Episodes : []),
                "" => !deleted.ContainsKey(rk) && Metadata(rk) is { } found ? Items(found) : Response.Empty(404),
                _ => Container(("size", 0)),
            };
        }
        if (Is(@"/library/parts/\d+/file\.mp4")) return Clip(r);
        if (Is(@"/library/parts/\d+/indexes/sd")) return Response.Empty(404);
        return Response.Empty(path.StartsWith("/:/") || path.StartsWith("/library/parts/") || path.StartsWith("/video/") ? 200 : 404);
    }

    private IEnumerable<JsonObject> ServerSettings()
    {
        JsonObject Setting(string id, string label, string type, string group, bool advanced = false, bool hidden = false, string? choices = null)
        {
            var value = Settings.GetValueOrDefault(id, "");
            return Obj(
                ("id", id), ("label", label), ("summary", $"About {label}."), ("type", type), ("group", group), ("advanced", advanced), ("hidden", hidden),
                // Plex sends real booleans and numbers.
                ("value", type switch { "bool" => value == "true", "int" => int.Parse(value), _ => value }), ("enumValues", choices));
        }

        yield return Setting("FriendlyName", "Friendly name", "text", "general");
        yield return Setting("allowMediaDeletion", "Allow media deletion", "bool", "library");
        yield return Setting("ScannerLowPriority", "Run scanner tasks at a lower priority", "bool", "library", advanced: true);
        yield return Setting("TranscoderQuality", "Transcoder quality", "int", "transcoder", choices: "0:Automatic|1:Prefer higher speed|2:Prefer higher quality");
        yield return Setting("SecretThing", "Not for people", "text", "", hidden: true);
    }

    /// <summary>The clip with byte ranges, like a real server: players seek with them.</summary>
    private static Response Clip(Request r)
    {
        var range = Regex.Match(r.Headers.GetValueOrDefault("Range") ?? "", @"bytes=(\d+)-(\d*)");
        if (!range.Success) return new Response(200, video, "video/mp4");
        var start = int.Parse(range.Groups[1].Value);
        if (start >= video.Length) return Response.Empty(416);
        var end = Math.Min(int.TryParse(range.Groups[2].Value, out var e) ? e : int.MaxValue, video.Length - 1);
        return new Response(206, video[start..(end + 1)], "video/mp4", $"bytes {start}-{end}/{video.Length}");
    }
}
