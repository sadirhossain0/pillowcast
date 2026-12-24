using System.Buffers.Binary;
using System.Text.Json.Nodes;

namespace Pillowcast.Tests;

public class CoreTest : AppTest
{
    private static JsonObject J(string text) => (JsonObject)JsonNode.Parse(text)!;

    // Plex's answers

    [Fact]
    public void AnEpisodeWithMarkersStreamsAndProgress()
    {
        var item = PlexItem.From(J("""
            {"ratingKey": 211, "type": "episode", "title": "The Porch Light", "grandparentTitle": "Sleepy Hollow Lane", "index": "3",
              "parentIndex": 1, "duration": 40000, "viewOffset": 10000,
              "Marker": [{"type": "credits", "startTimeOffset": 34000, "endTimeOffset": 40000}, {"type": "intro", "startTimeOffset": 2000, "endTimeOffset": 8000},
                {"type": "commercial", "startTimeOffset": 1, "endTimeOffset": 2}, {"type": "intro", "startTimeOffset": 9000, "endTimeOffset": 9000}],
              "Media": {"Part": [{"id": 7, "key": "/library/parts/7/file.mkv", "indexes": "sd", "Stream": [{"id": 1, "streamType": 1},
                {"id": 2, "streamType": 2, "displayTitle": "English"}, {"id": 3, "streamType": 3, "key": "/library/streams/3", "language": "French"}]}]}}
            """));
        Assert.Equal("211", item.RatingKey);
        Assert.Equal(3, item.Index);
        Assert.True(item.IsPlayable);
        Assert.Equal("S1 · E3", item.EpisodeCode);
        Assert.Equal(0.25, item.Progress);
        Assert.Equal(["intro", "credits"], item.Markers.Select(m => m.Type));
        Assert.Equal(2.0, item.Markers[0].Start);
        Assert.True(item.Part!.HasPreviewThumbnails);
        Assert.Equal("English", Assert.Single(item.Part.AudioStreams).Label);
        Assert.True(Assert.Single(item.Part.SubtitleStreams).IsExternal);
    }

    [Fact]
    public void ConnectionsAreRankedLocalFirstRelayLast()
    {
        var r = new PlexResource(J("""
            {"name": "S", "provides": "server,player", "clientIdentifier": "x", "connections": [{"uri": "a", "relay": true},
              {"uri": "b", "local": true, "protocol": "http"}, {"uri": "c", "local": "1", "protocol": "https"}, {"uri": "d"}]}
            """));
        Assert.True(r.IsServer);
        Assert.Equal(["c", "b", "d", "a"], r.Connections.OrderBy(c => c.Rank).Select(c => c.Uri));
    }

    [Fact]
    public void TimesAndQueries()
    {
        Assert.Equal("1:05", Text.Time(65));
        Assert.Equal("1:02:05", Text.Time(3725));
        Assert.Equal("1 min", Text.Minutes(1));
        Assert.Equal("1 hr 30 min", Text.Minutes(90));
        Assert.Equal("a+b=c%26d&x=y", Http.Encode([("a b", "c&d"), ("x", "y")]));
    }

    [Fact]
    public void HomeUsersFromTheOldXmlEndpoint()
    {
        var user = new PlexHomeUser(Assert.Single(PlexTV.XmlElements("""<MediaContainer><User id="5" uuid="abc" title="Kid &amp; Co" protected="1"/></MediaContainer>""", "User")));
        Assert.Equal((5L, "Kid & Co", true), (user.Id, user.Title, user.IsProtected));
    }

    // Playback rules

    [Fact]
    public void AStreamCountsAsStalledOnlyAfter20SecondsInARow()
    {
        var watch = new StallWatch();
        bool At(int seconds, bool stalled = true) => watch.Update(stalled, seconds * 1000L);
        Assert.False(At(0));
        Assert.False(At(19));
        Assert.False(At(19, stalled: false));
        Assert.False(At(20));
        Assert.False(At(39));
        Assert.True(At(40));
        Assert.False(At(41)); // Then it starts counting again.
        watch.Reset();
        Assert.False(At(62));
        Assert.True(At(82));
    }

    [Fact]
    public void RecoveryWaitsLongerEachTimeAndGivesUpAfterThreeMinutes()
    {
        var r = new Recovery();
        Assert.Equal([0, 2000, 4000, 8000, 15000, 15000], Enumerable.Range(0, 6).Select(_ => r.Next(1000)).ToList());
        Assert.Null(r.Next(1000 + Recovery.Limit + 1));
        Assert.False(r.IsActive);
        Assert.Equal(0, r.Next(500_000));
        r.Recovered(501_000);
        Assert.False(r.IsActive);
        Assert.Equal(2000, r.Next(502_000)); // Lost again straight away: keeps counting.
        // Only tries the server answered say something about the file.
        Assert.Equal([false, false, false, true], Enumerable.Range(0, 4).Select(_ => r.OpenedInVain()).ToList());
        r.Stop();
        Assert.False(r.OpenedInVain());
    }

    [Fact]
    public void AVideoThatStopsEarlyWasCutOffUnlessItStopsThereEveryTime()
    {
        Assert.True(Rules.EndedEarly(600, 2400));
        Assert.False(Rules.EndedEarly(2390, 2400));
        Assert.False(Rules.EndedEarly(38, 40));
        Assert.False(Rules.EndedEarly(600, 0));
        Assert.False(Rules.EndedEarly(602, 2400, lastEarlyEnd: 600));
        Assert.True(Rules.EndedEarly(900, 2400, lastEarlyEnd: 600));
    }

    [Fact]
    public void IntrosAndCreditsSkipByThemselves()
    {
        static PlexMarker Marker(string type) => new(1, type, 1, 9, type == "credits");
        Assert.True(Prefs.Bool(Prefs.AutoSkipIntro) && Prefs.Bool(Prefs.AutoSkipCredits));
        Assert.Equal(AutoSkip.Skip, Rules.AutoSkipAction(Marker("intro"), true, false, false, false));
        Assert.Equal(AutoSkip.None, Rules.AutoSkipAction(Marker("intro"), false, true, false, true));
        // Credits go on to the next episode only when it would play anyway.
        var credits = Marker("credits");
        Assert.Equal(AutoSkip.Skip, Rules.AutoSkipAction(credits, true, true, skipGoesToNext: true, nextWouldPlay: true));
        Assert.Equal(AutoSkip.ToMarkerEnd, Rules.AutoSkipAction(credits, true, true, skipGoesToNext: true, nextWouldPlay: false));
        Assert.Equal(AutoSkip.Skip, Rules.AutoSkipAction(credits, true, true, skipGoesToNext: false, nextWouldPlay: false));
        Assert.Equal(AutoSkip.None, Rules.AutoSkipAction(credits, true, false, skipGoesToNext: true, nextWouldPlay: true));
    }

    [Fact]
    public void PreviewPicturesAreFoundByTime()
    {
        byte[][] frames = [[1, 1], [2, 2, 2], [3]];
        var header = new byte[64 + 4 * 8];
        ((byte[])[0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]).CopyTo(header, 0);
        void Put(int at, int value) => BinaryPrimitives.WriteInt32LittleEndian(header.AsSpan(at), value);
        Put(12, 3);
        Put(16, 2000);
        var offset = header.Length;
        for (var i = 0; i < 4; i++)
        {
            Put(64 + i * 8, i == 3 ? -1 : i);
            Put(68 + i * 8, offset);
            if (i < 3) offset += frames[i].Length;
        }
        var previews = PreviewThumbnails.Parse([.. header, .. frames.SelectMany(f => f)])!;
        Assert.Equal(3, previews.Count);
        Assert.Equal(frames[0], previews.Jpeg(previews.IndexAt(0)));
        Assert.Equal(frames[1], previews.Jpeg(previews.IndexAt(3.9)));
        Assert.Equal(frames[2], previews.Jpeg(previews.IndexAt(100)));
        Assert.Null(PreviewThumbnails.Parse(new byte[100]));
        Assert.Null(PreviewThumbnails.Parse(new byte[3]));
    }

    // Links

    [Fact]
    public void LinksToPlaySomething()
    {
        Assert.Equal(new ShortcutLink.Play("Friends", true, false, new SleepCommand.Minutes(45)), ShortcutLink.Parse("pillowcast://play?show=Friends&sleep=45"));
        Assert.Equal(new ShortcutLink.Play("Heat", false, true, null), ShortcutLink.Parse("pillowcast://watch?title=Heat&private"));
        Assert.Equal(new ShortcutLink.Play("The Office", true, false, null), ShortcutLink.Parse("pillowcast://play?show=The%20Office"));
        Assert.Null(ShortcutLink.Parse("pillowcast://play"));
        Assert.Null(ShortcutLink.Parse("https://example.com/play?show=x"));
    }

    [Fact]
    public void LinksForTheSleepTimerAndThePlayer()
    {
        static SleepCommand? Sleep(string s) => (ShortcutLink.Parse($"pillowcast://{s}") as ShortcutLink.SetSleep)?.Command;
        Assert.Equal(new SleepCommand.Minutes(30), Sleep("sleep?minutes=30"));
        Assert.Equal(new SleepCommand.Minutes(1440), Sleep("sleep?minutes=99999"));
        Assert.Equal(new SleepCommand.Off(), Sleep("sleep?minutes=0"));
        Assert.Equal(new SleepCommand.AfterEpisodes(2), Sleep("sleep?episodes=2"));
        Assert.Equal(new SleepCommand.AfterEpisodes(0), Sleep("timer?end"));
        Assert.Equal(new SleepCommand.Off(), Sleep("sleep?off"));
        Assert.Null(Sleep("sleep"));
        Assert.Equal(new ShortcutLink.Pause(), ShortcutLink.Parse("pillowcast://pause"));
        // Windows adds a slash to a link that has only a host.
        Assert.Equal(new ShortcutLink.Pause(), ShortcutLink.Parse("pillowcast://pause/"));
        Assert.Equal(new ShortcutLink.Pause(), ShortcutLink.Parse("pillowcast:pause"));
        Assert.Equal(new ShortcutLink.Resume(), ShortcutLink.Parse("pillowcast://resume"));
        Assert.Equal(new ShortcutLink.Toggle(), ShortcutLink.Parse("pillowcast://play-pause"));
        Assert.Equal(new ShortcutLink.Mix(60), ShortcutLink.Parse("pillowcast://mix?sleep=60"));
        Assert.Equal(new ShortcutLink.Mix(null), ShortcutLink.Parse("PILLOWCAST://SleepMix"));
    }

    // Sleep timer

    [Fact]
    public void TheTimerCountsDownThenFires()
    {
        var t = new SleepTimer();
        var (fired, starts) = (0, 0);
        t.OnFire = () => fired++;
        t.OnStart = () => starts++;
        t.Start(1);
        Assert.Equal("1:00", t.ShortLabel);
        t.Advance(30);
        t.Extend(1);
        Assert.Equal(90.0, t.Remaining);
        Assert.Equal(1, starts); // Adding to a countdown isn't a new start.
        t.Advance(90);
        Assert.Equal(1, fired);
        Assert.False(t.IsActive);
    }

    [Fact]
    public void AfterNMoreEpisodes()
    {
        var t = new SleepTimer();
        new SleepCommand.AfterEpisodes(2).Apply(t);
        Assert.Equal("+2", t.ShortLabel);
        Assert.False(t.ItemEnded());
        Assert.False(t.ItemEnded());
        Assert.Equal("Sleeping after this video", t.EndOfItemLabel);
        Assert.True(t.ItemEnded());
        Assert.False(t.IsActive);
        Assert.False(t.ItemEnded());
        t.Extend(SleepTimer.Snooze);
        Assert.Equal(SleepMode.Countdown, t.Mode);
        new SleepCommand.Off().Apply(t);
        Assert.Equal(SleepMode.Off, t.Mode);
        Assert.Equal(180.0, SleepTimer.FadeDuration);
        Prefs.Set(Prefs.SleepFadeMinutes, 10);
        Assert.Equal(600.0, SleepTimer.FadeDuration);
    }

    // Bedtime

    private static JournalItem Ep(int n, string show = "Lane") => new("s", $"{n}", show, Season: 1, Episode: n);
    private static long Millis(int day, int hour) => new DateTimeOffset(new DateTime(2026, 3, day, hour, 0, 0, DateTimeKind.Local)).ToUnixTimeMilliseconds();

    [Fact]
    public void WhatYouSleptThroughAndWhenInWords()
    {
        static string Slept(params JournalItem[] items) => new DozeRecord("0", 0, Ep(1), 10, false, [.. items]).SleptSummary;
        Assert.Equal("episode 4", Slept(Ep(4)));
        Assert.Equal("episodes 4–6", Slept(Ep(4), Ep(5), Ep(6)));
        Assert.Equal("episodes 4, 6", Slept(Ep(4), Ep(6)));
        Assert.Equal("the next 2 videos", Slept(Ep(4), Ep(5, "Other")));

        static string At(int day, int hour) => new DozeRecord("0", Millis(day, hour), Ep(1), 0, false, []).WhenText(Millis(12, 9)); // A Thursday morning.
        Assert.Equal("last night", At(12, 1));
        Assert.Equal("last night", At(11, 23));
        Assert.Equal("yesterday", At(11, 14));
        Assert.Equal("on Tuesday", At(10, 23));
    }

    [Fact]
    public void TheJournalAndSleepMixSurviveARestart()
    {
        var record = new DozeRecord("1", Time.Now, Ep(2), 42, false, [Ep(3)]);
        SleepJournal.Shared.Add(record);
        var show = new PlexItem { RatingKey = "200", Type = "show", Title = "Lane", ServerID = "s" };
        SleepMix.Shared.Toggle(show);
        SleepMix.Shared.Block(new PlexItem { RatingKey = "7", Type = "episode", Title = "E", ServerID = "s" });
        Reload();
        Assert.Equal(record.ToJson().ToJsonString(), Assert.Single(SleepJournal.Shared.Records).ToJson().ToJsonString());
        Assert.True(SleepJournal.Shared.BannerRecord!.NeedsAnswer);
        Assert.Equal("Lane", Assert.Single(SleepMix.Shared.Shows).Title);
        Assert.Equal(["s/7"], SleepMix.Shared.Blocked);
        SleepMix.Shared.Toggle(show);
        SleepMix.Shared.ClearBlocked();
        Reload();
        Assert.Empty(SleepMix.Shared.Shows);
        Assert.Empty(SleepMix.Shared.Blocked);
    }

    [Fact]
    public void TheMixKeepsToWatchedEpisodesAndNeverBlockedOrRepeatedOnes()
    {
        static PlexItem E(string key, bool watched) => new() { RatingKey = key, Type = "episode", Title = key, ViewCount = watched ? 1 : null };
        PlexItem[] eps = [E("1", true), E("2", false), E("3", true), E("4", true)];
        static string Keys(IEnumerable<PlexItem> l) => string.Join(",", l.Select(i => i.RatingKey));
        Assert.Equal("1,3,4", Keys(SleepMix.Pool(eps, watchedOnly: true)));
        Assert.Equal("2", Keys(SleepMix.Pool([eps[1]], watchedOnly: true)));
        Assert.Equal("4", Keys(SleepMix.Pool(eps, current: eps[0].Id, blocked: [eps[2].Id], watchedOnly: true)));
        Assert.Equal("1,4", Keys(SleepMix.Pool(eps, recent: [eps[1].Id, eps[2].Id])));
        Assert.Equal(4, SleepMix.Pool(eps, recent: eps.Select(e => e.Id)).Count);
    }

    [Fact]
    public void HowLongFallingAsleepTakes()
    {
        Assert.Null(SleepStats.Typical([20, 25, 30, 22]));
        double[] nights = [24, 18, 31, 22, 27, 40, 20];
        Assert.Equal(24, SleepStats.Typical(nights));
        // Four nights in five fall asleep by 31 minutes: 31 + 10 → 45.
        Assert.Equal(45, SleepStats.Suggest(nights));
        Assert.Equal(120, SleepStats.Suggest([100, 110, 115, 120, 130]));
        Assert.Equal(15, SleepStats.Suggest([3, 4, 5, 2, 4]));

        const long minute = 60_000, day = 24 * 60 * minute;
        var night = Millis(1, 23);
        SleepStats.Shared.Note(night, night + 20 * minute);
        SleepStats.Shared.Note(night + 50 * minute, night + 80 * minute); // Later the same night: replaces it.
        SleepStats.Shared.Note(night + day, night + day + 25 * minute);
        SleepStats.Shared.Note(night + day, night + day + 20_000); // Too short to count.
        Reload();
        Assert.Equal([25, 30], SleepStats.Shared.Nights.Select(n => n.Minutes));
        for (var i = 2; i <= 4; i++) SleepStats.Shared.Note(night + i * day, night + i * day + (20 + i) * minute);
        Assert.Equal("You usually drift off about 24 minutes in.", SleepStats.Shared.Sentence);
    }

    [Fact]
    public void GoToSleepPlaysTheMixOrWhatYouWereWatching()
    {
        var episode = new PlexItem { RatingKey = "77", Type = "episode", Title = "Pilot", ServerID = "srv", GrandparentTitle = "Night Shift", ParentIndex = 2, Index = 4 };
        var mix = GoToSleep.Plan([episode], 3, 45, true)!;
        Assert.True(mix.Request is { SleepMix: true, IsPrivate: true, StartDimmed: true });
        Assert.Equal(new SleepCommand.Minutes(45), mix.Request.Sleep);
        Assert.Equal("Your Sleep Mix (3 shows) · 45-minute sleep timer · screen dimmed", mix.Summary);
        var last = GoToSleep.Plan([episode], 0, 0, false)!;
        Assert.Equal(("77", "srv"), (last.Request.RatingKey, last.Request.ServerID));
        Assert.Null(last.Request.Sleep);
        Assert.Equal("Night Shift S2 E4 · no sleep timer", last.Summary);
        Assert.Null(GoToSleep.Plan([], 0, 60, false));
        Assert.Equal(60, Prefs.Int(Prefs.GoToSleepMinutes));
    }

    // Coming from the Flutter app

    [Fact]
    public void SettingsSleepMixAndJournalComeAlongFromTheAppBeforeThisOne()
    {
        File.Delete(Path.Combine(Folder, "settings.json"));
        File.WriteAllText(Path.Combine(Folder, "shared_preferences.json"), new JsonObject
        {
            ["flutter.autoplayNext"] = false,
            ["flutter.goToSleepMinutes"] = 90,
            ["flutter.look"] = "ember",
            ["flutter.playerVolume"] = 80.0,
            ["flutter.sleepEndAction"] = "displayOff",
            ["flutter.sleepMixShows"] = """[{"serverID":"s","ratingKey":"200","title":"Lane"}]""",
            ["flutter.sleepJournal"] = $$"""[{"id":"a1","date":"{{Clock.GetUtcNow().LocalDateTime.AddHours(-5):yyyy-MM-ddTHH:mm:ss.ffffff}}","item":{"serverID":"s","ratingKey":"5","title":"Lane","season":1,"episode":2},"position":61.5}]""",
        }.ToJsonString());
        Reload();
        Assert.False(Prefs.Bool(Prefs.Autoplay));
        Assert.Equal(90, Prefs.Int(Prefs.GoToSleepMinutes));
        Assert.Equal("ember", Prefs.String(Prefs.Look));
        Assert.Equal(80, Prefs.Double(Prefs.Volume));
        Assert.Equal(SleepEndAction.DisplayOff, SleepEndAction.Current);
        Assert.Equal("Lane", Assert.Single(SleepMix.Shared.Shows).Title);
        var night = Assert.Single(SleepJournal.Shared.Records);
        Assert.Equal(61.5, night.Position);
        Assert.InRange(Time.Now - night.Date, 4 * 3600_000L, 6 * 3600_000L);
        // Only once: later changes stay.
        Prefs.Set(Prefs.Autoplay, true);
        Reload();
        Assert.True(Prefs.Bool(Prefs.Autoplay));
    }

    [Fact]
    public void TheSignInIsKeptEncryptedAndComesAlongToo()
    {
        if (!OperatingSystem.IsWindows()) return; // Only Windows has this encryption.
        File.WriteAllBytes(Path.Combine(Folder, "flutter_secure_storage.dat"), System.Security.Cryptography.ProtectedData.Protect(
            """{"plex-user-token":"from before"}"""u8.ToArray(), null, System.Security.Cryptography.DataProtectionScope.CurrentUser));
        Assert.Equal("from before", new WindowsSecrets(Folder).Read("plex-user-token"));
        new WindowsSecrets(Folder).Write("plex-profile-token", "kid's");
        Assert.Equal(("from before", "kid's"), (new WindowsSecrets(Folder).Read("plex-user-token"), new WindowsSecrets(Folder).Read("plex-profile-token")));
        new WindowsSecrets(Folder).Delete("plex-user-token");
        Assert.Null(new WindowsSecrets(Folder).Read("plex-user-token"));
        Assert.DoesNotContain("kid", File.ReadAllText(Path.Combine(Folder, "sign-in.dat")));
    }
}
