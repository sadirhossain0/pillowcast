using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Pillowcast;

public enum UpdatePhase { Idle, Checking, Downloading, Ready, UpToDate, Failed }

/// <summary>A release on GitHub with this platform's download.</summary>
/// <param name="Sha256">What GitHub lists for the download, lowercase hex.</param>
/// <param name="Notes">What's new: the release's notes from GitHub (Markdown), if it has any.</param>
public record UpdateRelease(string Version, string Download, string? Sha256, string? Notes);

/// <summary>
/// Keeps Pillowcast up to date from the project's GitHub releases. Downloads a newer version in the background;
/// "Restart to Update" (or the next launch) swaps it in and reopens Pillowcast. Every download is checked against
/// GitHub's checksum.
/// </summary>
public sealed partial class Updater(string currentVersion, string folder, string? latestRelease = null, string? installFolder = null) : Model
{
    public const string Asset = "Pillowcast-windows.zip";
    private const string Latest = "https://api.github.com/repos/sadirhossain0/pillowcast/releases/latest";
    private const int CheckHours = 6;
    private static readonly HttpClient client = new() { Timeout = Timeout.InfiniteTimeSpan };

    public UpdatePhase Phase { get => Get(field); private set => Set(ref field, value); }
    public string? Message { get => Get(field); private set => Set(ref field, value); }
    public UpdateRelease? Ready { get => Get(field); private set => Set(ref field, value); }

    /// <summary>Closes Pillowcast, once the installer waits for it.</summary>
    public Action Quit = () => { };

    private readonly string install = installFolder ?? AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar);
    private string Zip => Path.Combine(folder, Asset);
    private string Marker => Path.Combine(folder, "staged.json");

    public bool IsBusy => Phase is UpdatePhase.Checking or UpdatePhase.Downloading;
    public string Status => Phase switch
    {
        UpdatePhase.Idle => "Not checked yet",
        UpdatePhase.Checking => "Checking…",
        UpdatePhase.Downloading => "Downloading…",
        UpdatePhase.Ready => $"Version {Ready?.Version} is ready",
        UpdatePhase.UpToDate => "Up to date",
        _ => Message ?? "Couldn't check for updates",
    };

    // Versions

    /// <summary>Compares dotted version numbers: 1.10 is newer than 1.9, and 1.0 is the same as 1.0.0.</summary>
    public static int Compare(string a, string b)
    {
        static List<int> Parts(string v) => [.. v.TrimStart('v', 'V').Split('+')[0].Split('.').Select(p => int.TryParse(string.Concat(p.TakeWhile(char.IsAsciiDigit)), out var n) ? n : 0)];
        var (x, y) = (Parts(a), Parts(b));
        for (var i = 0; i < Math.Max(x.Count, y.Count); i++)
        {
            var order = x.ElementAtOrDefault(i).CompareTo(y.ElementAtOrDefault(i));
            if (order != 0) return order;
        }
        return 0;
    }

    /// <summary>Reads GitHub's "latest release" answer. Null when it has no download for Windows.</summary>
    public static UpdateRelease? Parse(JsonObject json)
    {
        if (json.Str("tag_name") is not { } tag || json.List("assets").FirstOrDefault(a => a.Str("name") == Asset) is not { } asset || asset.Str("browser_download_url") is not { } url) return null;
        var digest = asset.Str("digest");
        var notes = json.Str("body")?.Trim();
        return new(tag.TrimStart('v', 'V'), url, digest?.StartsWith("sha256:") == true ? digest[7..].ToLowerInvariant() : null, string.IsNullOrEmpty(notes) ? null : notes);
    }

    /// <summary>Release notes as plain lines; true marks a heading.</summary>
    public static List<(string Text, bool Heading)> NoteLines(string notes) =>
        [.. notes.Split('\n').Select(l => l.Trim()).Where(l => l.Length > 0).Select(line =>
        {
            var heading = line.StartsWith('#');
            var text = heading ? line.TrimStart('#').Trim() : Bullet().Replace(line, "•  ");
            text = Link().Replace(text, "$1").Replace("**", "").Replace("`", "");
            return (text, heading);
        })];

    [GeneratedRegex(@"^[-*]\s+")] private static partial Regex Bullet();
    [GeneratedRegex(@"\[([^\]]*)\]\([^)]*\)")] private static partial Regex Link();

    // Check and download

    /// <summary>Checks a little after launch and then every few hours, when automatic updates are on.</summary>
    public async Task KeepChecking()
    {
        await Time.Delay(20_000);
        while (true)
        {
            if (Prefs.Bool(Prefs.AutoUpdate) && !IsBusy && Phase != UpdatePhase.Ready) await Check();
            await Time.Delay(CheckHours * 3600_000);
        }
    }

    private static async Task<HttpResponseMessage> Fetch(string url, string version, double seconds)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        request.Headers.TryAddWithoutValidation("Accept", "application/vnd.github+json");
        request.Headers.TryAddWithoutValidation("User-Agent", $"Pillowcast/{version}");
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(seconds));
        return await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, limit.Token);
    }

    public async Task Check()
    {
        if (IsBusy) return;
        try
        {
            if (InstallProblem() is { } problem) throw new PlexException(problem);
            Phase = UpdatePhase.Checking;
            using var answer = await Fetch(latestRelease ?? Latest, currentVersion, 30);
            if (!answer.IsSuccessStatusCode) throw new PlexException("GitHub didn't answer the update check. Try again later.");
            var release = Json.Parse(await answer.Content.ReadAsStringAsync()) is JsonObject json ? Parse(json) : null;
            if (release == null) throw new PlexException("The newest release has no download for this device.");
            if (Compare(release.Version, currentVersion) <= 0)
            {
                Phase = UpdatePhase.UpToDate;
                return;
            }
            Phase = UpdatePhase.Downloading;
            await Download(release);
            Ready = release;
            Phase = UpdatePhase.Ready;
        }
        catch (Exception e) when (e is PlexException or HttpRequestException or IOException or UnauthorizedAccessException or OperationCanceledException)
        {
            Message = e is PlexException ? e.Message : e is OperationCanceledException ? "The update server took too long to answer." : $"Couldn't check for updates: {e.Message}";
            Phase = UpdatePhase.Failed;
        }
    }

    private void Forget()
    {
        if (Directory.Exists(folder)) Directory.Delete(folder, true);
    }

    /// <summary>Downloads into the updates folder, checks it against GitHub's checksum, and records it as ready to install.</summary>
    private async Task Download(UpdateRelease release)
    {
        Forget();
        Directory.CreateDirectory(folder);
        using var answer = await Fetch(release.Download, currentVersion, 60);
        if (!answer.IsSuccessStatusCode) throw new PlexException("The update couldn't be downloaded.");
        await using (var file = File.Create(Zip))
        {
            using var body = await answer.Content.ReadAsStreamAsync();
            var buffer = new byte[1 << 17];
            while (true)
            {
                // A download that stops arriving must not hold up later checks for ever.
                using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(60));
                var read = await body.ReadAsync(buffer, limit.Token);
                if (read == 0) break;
                await file.WriteAsync(buffer.AsMemory(0, read));
            }
        }
        if (release.Sha256 != null)
        {
            await using var file = File.OpenRead(Zip);
            var actual = Convert.ToHexStringLower(await SHA256.HashDataAsync(file));
            file.Close();
            if (actual != release.Sha256)
            {
                Forget();
                throw new PlexException("The update didn't match GitHub's checksum, so it wasn't installed.");
            }
        }
        await File.WriteAllTextAsync(Marker, new JsonObject { ["version"] = release.Version, ["file"] = Zip }.ToJsonString());
    }

    // Install

    /// <summary>Why Pillowcast can't replace its own files, if it can't (for example in Program Files).</summary>
    private string? InstallProblem()
    {
        var probe = Path.Combine(install, ".pillowcast-update-check");
        try
        {
            File.WriteAllText(probe, "");
            File.Delete(probe);
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return $"Pillowcast can't update itself in {install}. Unzip it into a folder you can change, such as your Documents or Desktop.";
        }
    }

    /// <summary>"Restart to Update": installs the downloaded version and reopens Pillowcast.</summary>
    public void Install()
    {
        if (Phase != UpdatePhase.Ready) return;
        if (StartInstaller()) Quit();
    }

    /// <summary>
    /// An update downloaded earlier is installed as Pillowcast starts, before any window opens. True when Pillowcast
    /// should close so the installer can replace it.
    /// </summary>
    public bool InstallStaged()
    {
        if (!Prefs.Bool(Prefs.AutoUpdate)) return false;
        try
        {
            if (!File.Exists(Marker)) return false;
            var staged = Json.Parse(File.ReadAllText(Marker)) as JsonObject;
            if (staged?.Str("version") is { } version && Compare(version, currentVersion) > 0 && File.Exists(Zip)) return InstallProblem() == null && StartInstaller();
            Forget();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return false;
    }

    private bool StartInstaller()
    {
        try
        {
            var script = Path.Combine(Path.GetTempPath(), $"pillowcast-update-{Environment.ProcessId}.ps1");
            // With a byte order mark, so that Windows PowerShell reads other alphabets in folder names correctly.
            File.WriteAllText(script, Script(Environment.ProcessId, Zip, install, folder, Path.Combine(install, "pillowcast.exe")), new System.Text.UTF8Encoding(true));
            Process.Start(new ProcessStartInfo("powershell.exe", ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", script]) { CreateNoWindow = true, UseShellExecute = false })?.Dispose();
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        {
            Message = $"The update couldn't be installed: {e.Message}";
            Phase = UpdatePhase.Failed;
            return false;
        }
    }

    /// <summary>Waits for Pillowcast to close, copies the new files over the old ones, and reopens it.</summary>
    public static string Script(int pid, string zip, string installFolder, string stagingFolder, string? reopen)
    {
        static string Q(string s) => $"'{s.Replace("'", "''")}'";
        return $$"""
            $ErrorActionPreference = 'Continue'
            $app = Get-Process -Id {{pid}} -ErrorAction SilentlyContinue
            # Pillowcast didn't close after all: leave it alone.
            if ($app -and -not $app.WaitForExit(60000)) { 'Pillowcast is still running.'; exit 0 }
            $tmp = Join-Path ([IO.Path]::GetTempPath()) ('pillowcast-update-' + [guid]::NewGuid())
            $failed = 0
            try {
              # .NET's own unzip: Expand-Archive breaks when another PowerShell's module path leaks in.
              Add-Type -AssemblyName System.IO.Compression.FileSystem
              [IO.Compression.ZipFile]::ExtractToDirectory({{Q(zip)}}, $tmp)
              # /IS /IT: replace every file, even one whose size and time look unchanged.
              robocopy $tmp {{Q(installFolder)}} /E /IS /IT /R:3 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
              'robocopy finished with code ' + $LASTEXITCODE
              # robocopy codes 8 and up mean some files were not copied.
              if ($LASTEXITCODE -ge 8) { $failed = 1 }
            } catch {
              'The update could not be installed: ' + $_
              $failed = 1
            } finally {
              Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
              Remove-Item -LiteralPath {{Q(stagingFolder)}} -Recurse -Force -ErrorAction SilentlyContinue
            }
            {{(reopen == null ? "" : $"Start-Process -FilePath {Q(reopen)}")}}
            exit $failed
            """;
    }

    /// <summary>
    /// Pillowcast 1.0.5 and earlier was built with Flutter, and an update only adds and replaces files. Takes away the
    /// ones it left behind: only those, by name, and only from Pillowcast's own folder.
    /// </summary>
    public static void RemoveOldApp(string installFolder)
    {
        if (!File.Exists(Path.Combine(installFolder, "flutter_windows.dll"))) return;
        string[] files =
        [
            "app_links_plugin.dll", "cnativeapi.dll", "dartjni.dll", "flutter_secure_storage_windows_plugin.dll", "libEGL.dll", "libGLESv2.dll",
            "media_kit_libs_windows_video_plugin.dll", "media_kit_video_plugin.dll", "url_launcher_windows_plugin.dll", "vk_swiftshader.dll", "vulkan-1.dll", "zlib.dll",
            "data/app.so", "data/icudtl.dat",
        ];
        try
        {
            foreach (var file in files) File.Delete(Path.Combine(installFolder, file));
            var data = Path.Combine(installFolder, "data");
            if (Directory.Exists(Path.Combine(data, "flutter_assets"))) Directory.Delete(Path.Combine(data, "flutter_assets"), true);
            if (Directory.Exists(data) && !Directory.EnumerateFileSystemEntries(data).Any()) Directory.Delete(data);
            // Last, so that a clean-up that was interrupted is finished next time.
            File.Delete(Path.Combine(installFolder, "flutter_windows.dll"));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
