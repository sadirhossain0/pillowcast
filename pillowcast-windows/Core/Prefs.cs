using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Pillowcast;

/// <summary>Settings. Screens that read one are drawn again when it changes.</summary>
public static class Prefs
{
    public const string Quality = "streamQuality";
    public const string Autoplay = "autoplayNext";
    public const string SleepFade = "sleepFadeOut";
    public const string SleepFadeMinutes = "sleepFadeMinutes";
    public const string SleepAction = "sleepEndAction";
    public const string Volume = "playerVolume";
    public const string AutoSkipIntro = "autoSkipIntro";
    public const string AutoSkipCredits = "autoSkipCredits";
    public const string StillWatching = "stillWatchingMinutes";
    public const string BedtimeLook = "bedtimeLook";
    public const string SleptThrough = "sleptThroughEpisodes";
    public const string KeepOnTop = "keepPlayerOnTop";
    public const string MiniOpacity = "miniPlayerOpacity";
    public const string MixMinutes = "sleepMixMinutes";
    public const string MixWatchedOnly = "sleepMixWatchedOnly";
    public const string HardwareVideo = "hardwareVideo";
    public const string AutoUpdate = "updateAutomatically";
    public const string SubtitleSize = "subtitleSize";
    public const string SubtitleBackground = "subtitleBackground";
    public const string HideSubtitles = "hideSubtitlesWhenSleeping";
    public const string GoToSleepMinutes = "goToSleepMinutes";
    public const string GoToSleepDims = "goToSleepDimsScreen";
    public const string DidBedtimeSetup = "didBedtimeSetup";
    public const string Look = "look";

    private static readonly Dictionary<string, JsonNode> defaults = new()
    {
        [Quality] = "original",
        [Autoplay] = true,
        [SleepFade] = true,
        [SleepFadeMinutes] = 3,
        [SleepAction] = "pause",
        [Volume] = 100.0,
        [AutoSkipIntro] = true,
        [AutoSkipCredits] = true,
        [StillWatching] = 60,
        [BedtimeLook] = true,
        [SleptThrough] = "ask",
        [MiniOpacity] = 1.0,
        [MixMinutes] = 60,
        [MixWatchedOnly] = true,
        [HardwareVideo] = true,
        [AutoUpdate] = true,
        [SubtitleSize] = 100,
        [SubtitleBackground] = "shadow",
        [GoToSleepMinutes] = 60,
        [Look] = "sidebar",
    };

    private sealed class Store : Model
    {
        public readonly JsonObject Values = [];
        public JsonNode? Read(string key)
        {
            Track(key);
            return Values[key] ?? defaults.GetValueOrDefault(key);
        }

        public void Write(string key, JsonNode? value)
        {
            if (JsonNode.DeepEquals(Values[key], value)) return;
            if (value == null) Values.Remove(key); else Values[key] = value;
            Changed(key);
            Save();
        }
    }

    private static Store store = new();
    private static string folder = "";
    private static bool saving;

    private static string FilePath => Path.Combine(folder, "settings.json");

    /// <summary>Reads the settings kept in <paramref name="folder"/>.</summary>
    public static void Load(string folder)
    {
        Prefs.folder = folder;
        Directory.CreateDirectory(folder);
        store = new();
        var saved = Read(FilePath);
        if (saved == null)
        {
            // The app before this one kept its settings, Sleep Mix and sleep journal in its own file.
            foreach (var (name, value) in Read(Path.Combine(folder, "shared_preferences.json")) ?? [])
                if (name.StartsWith("flutter.") && value is JsonValue v) store.Values[name["flutter.".Length..]] = v.DeepClone();
            if (store.Values.Count > 0) Write();
            return;
        }
        foreach (var (key, value) in saved) store.Values[key] = value?.DeepClone();
    }

    private static JsonObject? Read(string path)
    {
        try { return Json.Parse(File.ReadAllText(path)) as JsonObject; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    /// <summary>Several changes in a row, such as from a slider, are written once.</summary>
    private static async void Save()
    {
        if (saving) return;
        saving = true;
        await Task.Delay(300);
        if (saving) Write();
    }

    /// <summary>Writes changes that are still waiting. Call before closing.</summary>
    public static void Flush()
    {
        if (saving) Write();
    }

    private static void Write()
    {
        saving = false;
        try
        {
            // Never a half-written file, even if the computer goes off right now.
            File.WriteAllText(FilePath + ".new", store.Values.ToJsonString());
            File.Move(FilePath + ".new", FilePath, true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private static T Read<T>(string key, JsonValueKind[] kinds, Func<JsonNode, T> value, T otherwise)
    {
        foreach (var node in new[] { store.Read(key), defaults.GetValueOrDefault(key) }) if (node != null && kinds.Contains(node.GetValueKind())) return value(node);
        return otherwise;
    }

    private static double Number(JsonNode n) => double.Parse(n.ToJsonString(), System.Globalization.CultureInfo.InvariantCulture);

    public static bool Bool(string key) => Read(key, [JsonValueKind.True, JsonValueKind.False], n => n.GetValueKind() == JsonValueKind.True, false);
    public static int Int(string key) => Read(key, [JsonValueKind.Number], n => (int)Number(n), 0);
    public static double Double(string key) => Read(key, [JsonValueKind.Number], Number, 0.0);
    public static string String(string key) => StringOrNull(key) ?? "";
    public static string? StringOrNull(string key) => Read<string?>(key, [JsonValueKind.String], n => n.GetValue<string>(), null);

    public static void Set(string key, JsonNode value) => store.Write(key, value);
    public static void Remove(string key) => store.Write(key, null);
}

/// <summary>Where the Plex sign-in is kept.</summary>
public interface ISecretStore
{
    string? Read(string key);
    void Write(string key, string value);
    void Delete(string key);
}

/// <summary>Encrypted by Windows, so that only this person on this computer can read it.</summary>
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public sealed class WindowsSecrets(string folder) : ISecretStore
{
    private string FilePath => Path.Combine(folder, "sign-in.dat");

    private static JsonObject? Open(string path)
    {
        try { return Json.Parse(Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(path), null, DataProtectionScope.CurrentUser))) as JsonObject; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException) { return null; }
    }

    // The app before this one kept the same thing in its own file.
    private JsonObject Values => Open(FilePath) ?? Open(Path.Combine(folder, "flutter_secure_storage.dat")) ?? [];

    private void Save(JsonObject values) =>
        File.WriteAllBytes(FilePath, ProtectedData.Protect(Encoding.UTF8.GetBytes(values.ToJsonString()), null, DataProtectionScope.CurrentUser));

    public string? Read(string key) => Values.Str(key);

    public void Write(string key, string value)
    {
        var values = Values;
        values[key] = value;
        Save(values);
    }

    public void Delete(string key)
    {
        var values = Values;
        values.Remove(key);
        Save(values);
    }
}
