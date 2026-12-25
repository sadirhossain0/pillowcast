using System.Text.Json.Nodes;

namespace Pillowcast;

// Looking after a server you own, as Plex's own app does: its settings, who's watching, and renaming,
// refreshing or deleting what's in its libraries.

/// <summary>One of a Plex Media Server's own settings.</summary>
/// <param name="Type">"bool", "int", "double" or "text".</param>
public record PlexSetting(string Id, string Label, string Summary, string Type, string Group, bool Hidden, bool Advanced, string Value, List<(string Value, string Title)> Options)
{
    public PlexSetting(JsonObject j) : this(
        j.Str("id") ?? "", j.Str("label") ?? "", j.Str("summary") ?? "", j.Str("type") ?? "text", j.Str("group") ?? "", j.Bool("hidden"), j.Bool("advanced"),
        j.Str("value") ?? "", ParseOptions(j.Str("enumValues") ?? "")) { }

    public string Title => Label.Length > 0 ? Label : Id;
    public bool IsOn => Value == "1" || Value.Equals("true", StringComparison.OrdinalIgnoreCase);

    public string GroupTitle => Group switch
    {
        "" => "Other",
        "butler" => "Scheduled Tasks",
        "dlna" => "DLNA",
        _ => char.ToUpperInvariant(Group[0]) + Group[1..],
    };

    /// <summary>Whether the text typed for a number setting is a number.</summary>
    public bool Accepts(string text) => Type switch
    {
        "int" => long.TryParse(text, out _),
        "double" => double.TryParse(text, out _),
        _ => true,
    };

    public bool Matches(string words) => new[] { Title, Summary, Id }.Any(t => t.Contains(words, StringComparison.OrdinalIgnoreCase));

    /// <summary>Plex writes choices as "0:Never|1:Always", or just "a|b".</summary>
    public static List<(string, string)> ParseOptions(string text) => [.. text.Split('|', StringSplitOptions.RemoveEmptyEntries).Select(part =>
    {
        var pieces = part.Split(':', 2);
        return (pieces[0], pieces.Length > 1 && pieces[1].Length > 0 ? pieces[1] : pieces[0]);
    })];
}

/// <summary>Something playing on the server right now, on any device.</summary>
/// <param name="SessionID">What stopping it needs; null when the server doesn't say.</param>
public record PlexSession(string? SessionID, string Title, string User, string Player, string State)
{
    public PlexSession(JsonObject j) : this(
        (j["Session"] as JsonObject)?.Str("id"),
        Text.Join(" · ", j.Str("grandparentTitle"), j.Str("title")),
        (j["User"] as JsonObject)?.Str("title") ?? "Someone",
        j["Player"] is JsonObject p ? p.Str("title") ?? p.Str("product") ?? "a player" : "a player",
        (j["Player"] as JsonObject)?.Str("state") ?? "playing") { }
}

public static class Manage
{
    /// <summary>Plex's number for this kind of item, which editing needs.</summary>
    public static int? EditType(this PlexItem item) => item.Type switch { "movie" => 1, "show" => 2, "season" => 3, "episode" => 4, "collection" => 18, _ => null };
    public static bool CanBeManaged(this PlexItem item) => item.IsPlaylist || item.EditType() != null;

    /// <summary>What deleting this really does, for the confirmation.</summary>
    public static string DeleteWarning(this PlexItem item)
    {
        switch (item.Type)
        {
            case "playlist": return "This deletes the playlist. The videos in it stay in your library.";
            case "collection": return "This deletes the collection. The videos in it stay in your library.";
            case "show" or "season":
                var episodes = item.LeafCount switch { null or 0 => "every episode file", 1 => "its 1 episode file", var n => $"all {n} episode files" };
                return $"This deletes {episodes} from the server's disk. You can't undo it.";
        }
        var files = item.Media.SelectMany(m => m.Parts).Select(p => p.File).OfType<string>().ToList();
        var what = files.Count > 1 ? $"all {files.Count} of its files" : "the video file";
        return string.Join("\n\n", files.Take(3).Prepend($"This deletes {what} from the server's disk. You can't undo it."));
    }
}

public partial record PlexServer
{
    public async Task<List<PlexSetting>> Settings() => [.. (await Get("/:/prefs")).Json.List("Setting").Select(s => new PlexSetting(s)).Where(s => s.Id.Length > 0 && !s.Hidden)];
    public Task ChangeSetting(string id, string value) => Send("/:/prefs", "PUT", (id, value));
    public async Task<List<PlexSession>> Sessions() => [.. (await Get("/status/sessions")).Json.List("Metadata").Select(s => new PlexSession(s))];

    /// <summary>Plex shows <paramref name="reason"/> on the other device.</summary>
    public Task StopSession(string id, string reason) => Send("/status/sessions/terminate", query: [("sessionId", id), ("reason", reason)]);

    /// <summary>
    /// Changes the title and summary shown in the library, and locks them so a refresh keeps them. The file on disk
    /// keeps its name.
    /// </summary>
    public async Task Edit(PlexItem item, string title, string summary)
    {
        if (item.IsPlaylist)
        {
            await Send($"/playlists/{item.RatingKey}", "PUT", ("title", title), ("summary", summary));
            return;
        }
        // Items in lists don't always say which library they're in.
        var section = item.LibrarySectionID ?? (await Metadata(item.RatingKey)).LibrarySectionID;
        if (section == null || item.EditType() is not { } type) throw new PlexException("This can't be edited.");
        await Send(
            $"/library/sections/{section}/all", "PUT",
            ("type", $"{type}"), ("id", item.RatingKey), ("title.value", title), ("title.locked", "1"), ("summary.value", summary), ("summary.locked", "1"));
    }

    /// <summary>Deletes a video, season or show with its files, or a playlist or collection without them.</summary>
    public async Task Delete(PlexItem item)
    {
        try
        {
            await Send((item.IsPlaylist ? "/playlists/" : item.IsCollection ? "/library/collections/" : "/library/metadata/") + item.RatingKey, "DELETE");
        }
        catch (PlexException e) when (e.Status is >= 400 and < 500 and not 401 and not 404)
        {
            throw new PlexException(
                $"{Name} didn't allow it (HTTP {e.Status}). Deleting has to be allowed on the server: Settings → Server Settings → Library → “Allow media deletion”.", e.Status);
        }
    }

    public Task RefreshMetadata(string ratingKey) => Send($"/library/metadata/{ratingKey}/refresh", "PUT");
    public Task Analyze(string ratingKey) => Send($"/library/metadata/{ratingKey}/analyze", "PUT");

    /// <summary>Looks for new, moved and removed files. With <paramref name="everything"/>, also downloads all the details again.</summary>
    public Task Scan(string section, bool everything = false) => Send($"/library/sections/{section}/refresh", query: everything ? [("force", "1")] : []);

    /// <summary>Forgets items whose files have gone.</summary>
    public Task EmptyTrash(string section) => Send($"/library/sections/{section}/emptyTrash", "PUT");
}
