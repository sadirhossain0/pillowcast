using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Pillowcast;

using Query = IEnumerable<(string Key, string Value)>;

/// <summary>Who is asking: every request carries these headers so the server and plex.tv know the app and device.</summary>
public static class PlexIdentity
{
    public const string Product = "Pillowcast";
    public const string DeviceKind = "PC";
    public static string Version = "1.0.0";

    /// <summary>plex.tv, or a test server standing in for it.</summary>
    public static string PlexTv = "https://plex.tv";
    public static string AppPlexTv = "https://app.plex.tv";

    public static string ClientIdentifier
    {
        get
        {
            const string key = "plexClientIdentifier";
            if (Effect.Untracked(() => Prefs.StringOrNull(key)) is { Length: > 0 } known) return known;
            var made = Guid.NewGuid().ToString();
            Prefs.Set(key, made);
            return made;
        }
    }

    /// <summary>Header values must be plain ASCII.</summary>
    private static string Ascii(string text, string otherwise) => new string([.. text.Where(c => c is >= ' ' and <= '~')]) is { Length: > 0 } s ? s : otherwise;

    public static Dictionary<string, string> Headers => new()
    {
        ["X-Plex-Client-Identifier"] = ClientIdentifier,
        ["X-Plex-Product"] = Product,
        ["X-Plex-Version"] = Version,
        ["X-Plex-Platform"] = "Windows",
        ["X-Plex-Platform-Version"] = Environment.OSVersion.Version.ToString(),
        ["X-Plex-Device"] = DeviceKind,
        ["X-Plex-Device-Name"] = Ascii(Environment.MachineName, "Windows PC"),
        ["X-Plex-Provides"] = "player",
    };
}

public static class Http
{
    private static readonly HttpClient client = new(new SocketsHttpHandler { ConnectTimeout = TimeSpan.FromSeconds(10), PooledConnectionIdleTimeout = TimeSpan.FromSeconds(30) }) { Timeout = Timeout.InfiniteTimeSpan };

    public static string Encode(Query items) => string.Join('&', items.Select(i => $"{WebUtility.UrlEncode(i.Key)}={WebUtility.UrlEncode(i.Value)}"));

    private static int busy;
    /// <summary>Waits a moment for what's still being sent, such as "stopped" for a video, before the app goes away.</summary>
    public static void Finish(int milliseconds) => SpinWait.SpinUntil(() => Volatile.Read(ref busy) == 0, milliseconds);

    public static async Task<byte[]> Data(string url, string method = "GET", string? token = null, double seconds = 20, params IEnumerable<KeyValuePair<string, string>> extraHeaders)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri)) throw new PlexException("That address isn't valid.");
        using var request = new HttpRequestMessage(new HttpMethod(method), uri);
        request.Headers.TryAddWithoutValidation("Accept", "application/json");
        foreach (var (k, v) in PlexIdentity.Headers.Concat(extraHeaders)) request.Headers.TryAddWithoutValidation(k, v);
        if (token != null) request.Headers.TryAddWithoutValidation("X-Plex-Token", token);
        if (method is "POST" or "PUT") request.Content = new ByteArrayContent([]);
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(seconds));
        Interlocked.Increment(ref busy);
        try
        {
            using var response = await client.SendAsync(request, limit.Token).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
            {
                var code = (int)response.StatusCode;
                throw new PlexException(code == 401 ? "Your Plex sign-in has expired. Please sign in again." : $"The server answered with an error (HTTP {code}).", code);
            }
            return await response.Content.ReadAsByteArrayAsync(limit.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { throw new PlexException("The server took too long to answer."); }
        catch (Exception e) when (e is HttpRequestException or IOException) { throw new PlexException($"Couldn't reach the server ({e.Message})."); }
        finally { Interlocked.Decrement(ref busy); }
    }

    public static async Task<JsonNode?> Node(string url, string method = "GET", string? token = null)
    {
        var text = Encoding.UTF8.GetString(await Data(url, method, token).ConfigureAwait(false));
        if (string.IsNullOrWhiteSpace(text)) return new JsonObject();
        return Json.Parse(text) ?? throw new PlexException("The server sent a response Pillowcast couldn't read.");
    }

    public static async Task<JsonObject> Obj(string url, string method = "GET", string? token = null) => await Node(url, method, token).ConfigureAwait(false) as JsonObject ?? [];
}

/// <summary>plex.tv: sign-in, the account's servers, Plex Home profiles.</summary>
public static partial class PlexTV
{
    private static string Base => PlexIdentity.PlexTv;

    public static async Task<PlexPin> CreatePin() => new(await Http.Obj($"{Base}/api/v2/pins?strong=true", "POST"));
    public static async Task<PlexPin> CheckPin(long id) => new(await Http.Obj($"{Base}/api/v2/pins/{id}"));

    public static string AuthURL(string code) =>
        $"{PlexIdentity.AppPlexTv}/auth#?" + Http.Encode([("clientID", PlexIdentity.ClientIdentifier), ("code", code), ("context[device][product]", PlexIdentity.Product)]);

    public static async Task<PlexUser> User(string token) => new(await Http.Obj($"{Base}/api/v2/user", token: token));

    public static async Task<List<PlexResource>> Resources(string token) =>
        [.. (await Http.Node($"{Base}/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1", token: token) as JsonArray).Objects().Select(r => new PlexResource(r))];

    /// <summary>The account's Plex Home profiles: v2 JSON, falling back to the older XML endpoint.</summary>
    public static async Task<List<PlexHomeUser>> HomeUsers(string token)
    {
        try
        {
            List<PlexHomeUser> found = [.. (await Http.Obj($"{Base}/api/v2/home/users", token: token)).List("users").Select(u => new PlexHomeUser(u))];
            if (found.Count > 0) return found;
        }
        catch (PlexException) { }
        var text = Encoding.UTF8.GetString(await Http.Data($"{Base}/api/home/users", token: token));
        return [.. XmlElements(text, "User").Select(u => new PlexHomeUser(u))];
    }

    /// <summary>Switches to another Plex Home profile and returns that profile's token.</summary>
    public static async Task<string> SwitchHomeUser(PlexHomeUser user, string? pin, string token)
    {
        var suffix = string.IsNullOrEmpty(pin) ? "" : "?" + Http.Encode([("pin", pin)]);
        var last = new PlexException("Plex didn't switch profiles.");
        foreach (var endpoint in new[] { $"{Base}/api/v2/home/users/{user.Uuid}/switch", $"{Base}/api/home/users/{user.Id}/switch" })
        {
            try
            {
                if (TokenIn(Encoding.UTF8.GetString(await Http.Data(endpoint + suffix, "POST", token))) is { } found) return found;
            }
            catch (PlexException e)
            {
                if (e.Status is 401 or 403 or 422) throw new PlexException(string.IsNullOrEmpty(pin) ? $"{user.Title} is protected with a PIN." : "That PIN isn't right.");
                last = e;
            }
        }
        throw last;
    }

    private static string? TokenIn(string text)
    {
        IEnumerable<JsonObject> places = Json.Parse(text) is JsonObject j ? [j] : XmlElements(text, null);
        return places.SelectMany(p => new[] { p.Str("authToken"), p.Str("authenticationToken") }).FirstOrDefault(t => !string.IsNullOrEmpty(t));
    }

    /// <summary>The attributes of each element named <paramref name="name"/> (any element when null) in a small XML document.</summary>
    public static List<JsonObject> XmlElements(string xml, string? name)
    {
        List<JsonObject> found = [];
        foreach (Match tag in Tag().Matches(xml))
        {
            if (name != null && tag.Groups[1].Value != name) continue;
            var element = new JsonObject();
            foreach (Match a in Attribute().Matches(tag.Groups[2].Value)) element[a.Groups[1].Value] = WebUtility.HtmlDecode(a.Groups[2].Value);
            found.Add(element);
        }
        return found;
    }

    [GeneratedRegex("""<([A-Za-z_][\w:.-]*)((?:\s+[\w:.-]+\s*=\s*"[^"]*")*)\s*/?>""")]
    private static partial Regex Tag();
    [GeneratedRegex("([\\w:.-]+)\\s*=\\s*\"([^\"]*)\"")]
    private static partial Regex Attribute();
}

public record StreamQuality(string Key, string Title, int? MaxBitrate, string Resolution)
{
    public static readonly StreamQuality Original = new("original", "Maximum (play the original file)", null, "3840x2160");
    public static readonly StreamQuality[] All =
    [
        Original,
        new("mbps20", "20 Mbps, 1080p", 20000, "1920x1080"),
        new("mbps12", "12 Mbps, 1080p", 12000, "1920x1080"),
        new("mbps8", "8 Mbps, 1080p", 8000, "1920x1080"),
        new("mbps4", "4 Mbps, 720p", 4000, "1280x720"),
        new("mbps2", "2 Mbps, 720p", 2000, "1280x720"),
    ];

    public static StreamQuality Current => All.FirstOrDefault(q => q.Key == Prefs.String(Prefs.Quality)) ?? Original;
}

/// <summary>A connected media server.</summary>
public partial record PlexServer(string Name, string MachineID, string BaseURL, string Token, bool IsLocal = false, bool Owned = false)
{
    private const string LibraryPlugin = "com.plexapp.plugins.library";

    public class Container(JsonObject json, PlexServer server)
    {
        public JsonObject Json => json;
        private List<PlexItem> In(JsonObject j) => [.. j.List("Metadata").Select(m => PlexItem.From(m, server.MachineID)).Where(i => i.RatingKey.Length > 0)];
        public List<PlexItem> Items => In(json);
        public int Total => json.Int("totalSize") ?? json.Int("size") ?? json.List("Metadata").Count();
        public List<PlexLibrary> Libraries => [.. json.List("Directory").Select(d => new PlexLibrary(d, server.MachineID))];
        public List<PlexHub> Hubs => [.. json.List("Hub").Select(h => new PlexHub(h.Str("title") ?? "", h.Str("hubIdentifier") ?? "", In(h), server.MachineID, server.Name))];
    }

    public string Url(string path, Query? query = null, bool includeToken = false)
    {
        var items = (query ?? []).ToList();
        if (includeToken) items.Add(("X-Plex-Token", Token));
        var text = BaseURL.TrimEnd('/') + (path.StartsWith('/') ? path : "/" + path);
        return items.Count == 0 ? text : text + (path.Contains('?') ? "&" : "?") + Http.Encode(items);
    }

    public async Task<Container> Get(string path, params (string, string)[] query) =>
        new((await Http.Obj(Url(path, query), token: Token))["MediaContainer"] as JsonObject ?? [], this);

    public Task Send(string path, string method = "GET", params (string, string)[] query) => Http.Data(Url(path, query), method, Token);

    public async Task<bool> IsReachable(double seconds = 5)
    {
        try
        {
            await Http.Data(Url("/identity"), token: Token, seconds: seconds);
            return true;
        }
        catch (PlexException) { return false; }
    }

    public async Task<List<PlexLibrary>> Libraries() => (await Get("/library/sections")).Libraries;
    public async Task<List<PlexHub>> HomeHubs() => (await Get("/hubs", ("count", "16"))).Hubs;

    public async Task<(List<PlexItem> Items, int Total)> LibraryItems(string section, string sort = "titleSort", bool unwatchedOnly = false, int start = 0, int size = 60)
    {
        List<(string, string)> query = [("sort", sort), ("X-Plex-Container-Start", $"{start}"), ("X-Plex-Container-Size", $"{size}")];
        if (unwatchedOnly) query.Add(("unwatched", "1"));
        var c = await Get($"/library/sections/{section}/all", [.. query]);
        return (c.Items, c.Total);
    }

    /// <summary>What you've played most in a library.</summary>
    public async Task<List<PlexItem>> MostPlayed(string section) => [.. (await LibraryItems(section, "viewCount:desc", size: 10)).Items.Where(i => i.ViewCount > 0)];

    public async Task<PlexItem> Metadata(string ratingKey) =>
        (await Get($"/library/metadata/{ratingKey}", ("includeMarkers", "1"))).Items.FirstOrDefault() ?? throw new PlexException("That item is no longer on the server.");

    public async Task<List<PlexItem>> Items(string path) => (await Get(path)).Items;
    public Task<List<PlexItem>> Children(string ratingKey) => Items($"/library/metadata/{ratingKey}/children");
    public Task<List<PlexItem>> AllLeaves(string ratingKey) => Items($"/library/metadata/{ratingKey}/allLeaves");
    public Task<List<PlexItem>> PlaylistItems(string ratingKey) => Items($"/playlists/{ratingKey}/items");
    public Task<List<PlexItem>> Collections(string section) => Items($"/library/sections/{section}/collections");
    public async Task<List<PlexItem>> Extras(string ratingKey) => [.. (await Items($"/library/metadata/{ratingKey}/extras")).Where(i => i.Type == "clip")];
    public async Task<List<PlexItem>> Playlists() => [.. (await Get("/playlists", ("playlistType", "video"))).Items.Where(i => i.IsPlaylist)];
    public async Task<List<PlexItem>> ItemsWithActor(string section, int actorID) => (await Get($"/library/sections/{section}/all", ("actor", $"{actorID}"))).Items;

    public async Task<List<PlexItem>> Search(string text) =>
        [.. (await Get("/hubs/search", ("query", text), ("limit", "30"))).Hubs.SelectMany(h => h.Items).Where(i => i.Type is "movie" or "show" or "season" or "episode").DistinctBy(i => i.RatingKey)];

    /// <summary>"More Like This".</summary>
    public async Task<List<PlexItem>> Related(string ratingKey)
    {
        var c = await Get($"/library/metadata/{ratingKey}/related", ("count", "24"));
        return [.. c.Hubs.SelectMany(h => h.Items).Concat(c.Items).Where(i => i.Type is "movie" or "show" && i.RatingKey != ratingKey).DistinctBy(i => i.RatingKey)];
    }

    /// <summary>Timeline preview thumbnails, in Roku's BIF format.</summary>
    public Task<byte[]> PreviewThumbnails(int partID) => Http.Data(Url($"/library/parts/{partID}/indexes/sd"), token: Token, seconds: 60);

    public Task SetWatched(string ratingKey, bool watched) => Send(watched ? "/:/scrobble" : "/:/unscrobble", query: [("identifier", LibraryPlugin), ("key", ratingKey)]);

    /// <summary>Sets where a video resumes from, without playing it.</summary>
    public Task SetProgress(string ratingKey, double seconds) =>
        Send("/:/progress", query: [("key", ratingKey), ("identifier", LibraryPlugin), ("time", $"{(long)(seconds * 1000)}"), ("state", "stopped")]);

    /// <summary>Saves the audio / subtitle choice on the server. A subtitle ID of 0 turns subtitles off.</summary>
    public Task SelectStreams(int partID, int? audioID = null, int? subtitleID = null)
    {
        List<(string, string)> query = [("allParts", "1")];
        if (audioID != null) query.Add(("audioStreamID", $"{audioID}"));
        if (subtitleID != null) query.Add(("subtitleStreamID", $"{subtitleID}"));
        return Send($"/library/parts/{partID}", "PUT", [.. query]);
    }

    /// <summary>Tells the server where playback is: drives Continue Watching and watched status.</summary>
    public Task ReportTimeline(string ratingKey, string state, long timeMs, long durationMs, string session) => Http.Data(
        Url("/:/timeline", [
            ("ratingKey", ratingKey), ("key", $"/library/metadata/{ratingKey}"), ("state", state), ("time", $"{timeMs}"), ("duration", $"{durationMs}"),
            ("playbackTime", $"{timeMs}"), ("hasMDE", "1"),
        ]),
        token: Token,
        extraHeaders: [new("X-Plex-Session-Identifier", session)]).Quietly();

    public Task StopTranscode(string session) => Send("/video/:/transcode/universal/stop", query: [("session", session)]).Quietly();

    public string? ImageURL(string? path, int width, int height) =>
        string.IsNullOrEmpty(path) ? null
        : path.StartsWith("http") ? path
        : Url("/photo/:/transcode", [("width", $"{width}"), ("height", $"{height}"), ("minSize", "1"), ("upscale", "1"), ("url", path)], includeToken: true);

    public string? DirectPlayURL(PlexPart part) => string.IsNullOrEmpty(part.Key) ? null : Url(part.Key, includeToken: true);

    /// <summary>An HLS stream from Plex's transcoder, for a lower quality or a file that doesn't play as it is.</summary>
    public string TranscodeURL(string ratingKey, string session, StreamQuality quality)
    {
        List<(string, string)> query =
        [
            ("path", $"/library/metadata/{ratingKey}"), ("mediaIndex", "0"), ("partIndex", "0"), ("protocol", "hls"), ("fastSeek", "1"), ("copyts", "1"),
            ("directPlay", "0"), ("directStream", "1"), ("directStreamAudio", "1"), ("subtitles", "auto"),
            // Used when the server burns subtitles into the picture.
            ("subtitleSize", $"{Prefs.Int(Prefs.SubtitleSize)}"),
            ("audioBoost", "100"), ("location", IsLocal ? "lan" : "wan"), ("session", session), ("X-Plex-Session-Identifier", session),
            ("X-Plex-Client-Identifier", PlexIdentity.ClientIdentifier), ("X-Plex-Product", PlexIdentity.Product), ("X-Plex-Version", PlexIdentity.Version),
            ("X-Plex-Platform", "Chrome"), ("X-Plex-Device", PlexIdentity.DeviceKind),
        ];
        if (quality.MaxBitrate is { } rate)
            query.AddRange([("maxVideoBitrate", $"{rate}"), ("videoBitrate", $"{rate}"), ("videoResolution", quality.Resolution), ("videoQuality", "100")]);
        return Url("/video/:/transcode/universal/start.m3u8", query, includeToken: true);
    }

    public Dictionary<string, string> StreamHeaders(string session) => new(PlexIdentity.Headers) { ["X-Plex-Token"] = Token, ["X-Plex-Session-Identifier"] = session };
}

/// <summary>Picks the best address for a server.</summary>
public static class PlexConnector
{
    public static async Task<PlexServer> Connect(PlexResource resource, string userToken, string? preferredURI = null)
    {
        var token = resource.AccessToken ?? userToken;
        var known = resource.Connections.Where(c => c.Uri.Length > 0).ToList();
        var candidates = known.Where(c => !c.IPv6).ToList() is { Count: > 0 } v4 ? v4 : known;
        if (candidates.Count == 0) throw new PlexException($"{resource.Name} didn't publish any addresses to connect to.");
        PlexServer Server(PlexConnection c) => new(resource.Name, resource.ClientIdentifier, c.Uri, token, c.Local && !c.Relay, resource.Owned);

        // The address that worked last time is usually still right.
        if (candidates.FirstOrDefault(c => c.Uri == preferredURI) is { } last && await Server(last).IsReachable(4)) return Server(last);

        // Try every address at once; a local one wins immediately, others wait for the rest.
        PlexConnection? best = null;
        await foreach (var answer in Task.WhenEach(candidates.Select(async c => await Server(c).IsReachable(8) ? c : null)))
        {
            if (await answer is not { } c) continue;
            if (best == null || c.Rank < best.Rank) best = c;
            if (best.Rank <= 1) break;
        }
        return Server(best ?? throw new PlexException($"None of {resource.Name}'s addresses answered. Check that the server is running and reachable."));
    }
}
