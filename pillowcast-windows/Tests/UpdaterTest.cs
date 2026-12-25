using System.Diagnostics;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Pillowcast.Tests;

public class UpdaterTest : AppTest
{
    private string tag = "v2.0.0", asset = Updater.Asset;
    private string? digest;
    private byte[] download = Encoding.UTF8.GetBytes("the new version");
    private int downloads;
    private readonly MiniServer github;
    private readonly string install;

    public UpdaterTest()
    {
        MiniServer? server = null;
        server = github = new MiniServer(r =>
        {
            if (r.Path != "/download")
            {
                var entry = new JsonObject { ["name"] = asset, ["browser_download_url"] = $"{server!.Base}/download", ["digest"] = digest };
                return new Response(new JsonObject { ["tag_name"] = tag, ["assets"] = new JsonArray(entry) }.ToJsonString());
            }
            downloads++;
            return new Response(200, download, "application/zip");
        });
        install = Directory.CreateDirectory(Path.Combine(Folder, "It's Pillowcast ☾")).FullName;
    }

    public override void Dispose()
    {
        github.Dispose();
        base.Dispose();
    }

    private string Staging => Path.Combine(Folder, "updates");
    private Updater New(string version = "1.0.0") => new(version, Staging, $"{github.Base}/latest", install);

    private Updater Checked()
    {
        var updater = New();
        WaitFor(updater.Check);
        return updater;
    }

    [Theory]
    [InlineData("1.10.0", "1.9.0", 1)]
    [InlineData("v1.0.1", "1.0.0", 1)]
    [InlineData("1.0", "1.0.0", 0)]
    [InlineData("1.0.0+7", "1.0.0", 0)]
    [InlineData("0.9", "1.0", -1)]
    public void ComparesDottedNumbersNotText(string a, string b, int expected) => Assert.Equal(expected, Updater.Compare(a, b));

    [Fact]
    public void ReadsTheWindowsDownloadAndNotesFromTheRelease()
    {
        var release = Updater.Parse((JsonObject)JsonNode.Parse("""
            {"tag_name": "v1.2.3", "body": "  ## Fixes\n- Subtitles   ", "assets": [{"name": "Pillowcast-mac.zip", "browser_download_url": "https://example.com/mac"},
              {"name": "Pillowcast-windows.zip", "browser_download_url": "https://example.com/win", "digest": "sha256:ABC"}]}
            """)!)!;
        Assert.Equal(("1.2.3", "https://example.com/win", "abc"), (release.Version, release.Download, release.Sha256));
        Assert.Equal([("Fixes", true), ("•  Subtitles", false), ("See the docs and code.", false)], Updater.NoteLines(release.Notes + "\n\nSee **[the docs](https://x)** and `code`."));
        Assert.Null(Updater.Parse((JsonObject)JsonNode.Parse("""{"tag_name": "v1", "assets": []}""")!));
    }

    [Fact]
    public void UpToDateNothingIsDownloaded()
    {
        tag = "v1.0.0";
        Assert.Equal(UpdatePhase.UpToDate, Checked().Phase);
        Assert.Equal(0, downloads);
    }

    [Fact]
    public void ANewerVersionIsDownloadedCheckedAndMadeReady()
    {
        digest = $"sha256:{Convert.ToHexString(SHA256.HashData(download))}";
        var u = Checked();
        Assert.Equal((UpdatePhase.Ready, null), (u.Phase, u.Message));
        Assert.Equal("2.0.0", u.Ready?.Version);
        Assert.Equal(download, File.ReadAllBytes(Path.Combine(Staging, Updater.Asset)));
        // Installed already, by hand for example: the next launch has nothing to do.
        Assert.False(New("2.0.0").InstallStaged());
        Assert.False(Directory.Exists(Staging));
    }

    [Fact]
    public void ADownloadThatDoesntMatchGitHubsChecksumIsThrownAway()
    {
        digest = $"sha256:{new string('0', 64)}";
        var u = Checked();
        Assert.Equal(UpdatePhase.Failed, u.Phase);
        Assert.Contains("checksum", u.Message);
        Assert.Null(u.Ready);
        Assert.False(Directory.Exists(Staging));
    }

    [Fact]
    public void AReleaseWithoutADownloadForThisDeviceIsReported()
    {
        asset = "Pillowcast-mac.zip";
        var u = Checked();
        Assert.Equal(UpdatePhase.Failed, u.Phase);
        Assert.Contains("no download", u.Message);
    }

    [Fact]
    public void AFolderThatCantBeChangedIsReportedBeforeDownloading()
    {
        Directory.Delete(install);
        var u = Checked();
        Assert.Equal(UpdatePhase.Failed, u.Phase);
        Assert.Contains("Unzip it into a folder you can change", u.Message);
        Assert.Equal(0, downloads);
    }

    [Fact]
    public void TheInstallerReplacesTheFilesAndTidiesUp()
    {
        if (!OperatingSystem.IsWindows()) return; // It's a PowerShell script around robocopy.
        File.WriteAllText(Path.Combine(install, "pillowcast.exe"), "old");
        File.WriteAllText(Path.Combine(install, "mine.txt"), "kept");
        Directory.CreateDirectory(Staging);
        var zip = Path.Combine(Staging, Updater.Asset);
        using (var archive = ZipFile.Open(zip, ZipArchiveMode.Create))
            foreach (var name in new[] { "pillowcast.exe", "Assets/new.txt" })
            {
                using var writer = new StreamWriter(archive.CreateEntry(name).Open());
                writer.Write("new");
            }
        var script = Path.Combine(Folder, "install.ps1");
        File.WriteAllText(script, Updater.Script(int.MaxValue, zip, install, Staging, null), new UTF8Encoding(true));
        using var run = Process.Start(new ProcessStartInfo("powershell.exe", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script]) { RedirectStandardOutput = true, RedirectStandardError = true })!;
        var said = run.StandardOutput.ReadToEnd() + run.StandardError.ReadToEnd();
        Assert.True(run.WaitForExit(60_000) && run.ExitCode == 0, said);
        Assert.Equal(("new", "new", "kept"), (File.ReadAllText(Path.Combine(install, "pillowcast.exe")), File.ReadAllText(Path.Combine(install, "Assets", "new.txt")), File.ReadAllText(Path.Combine(install, "mine.txt"))));
        Assert.False(Directory.Exists(Staging));
    }

    [Fact]
    public void TheFlutterAppsFilesAreTakenAwayAndNothingElse()
    {
        void Put(string name)
        {
            var path = Path.Combine(install, name);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, "");
        }

        foreach (var name in new[] { "zlib.dll", "data/app.so", "data/mine.txt", "pillowcast.exe" }) Put(name);
        Updater.RemoveOldApp(install);
        Assert.True(File.Exists(Path.Combine(install, "zlib.dll"))); // Not the old app's folder.
        foreach (var name in new[] { "flutter_windows.dll", "data/icudtl.dat", "data/flutter_assets/fonts/a.ttf" }) Put(name);
        Updater.RemoveOldApp(install);
        Assert.Equal(["data/mine.txt", "pillowcast.exe"], Directory.EnumerateFiles(install, "*", SearchOption.AllDirectories).Select(f => Path.GetRelativePath(install, f).Replace('\\', '/')).Order());
    }
}
