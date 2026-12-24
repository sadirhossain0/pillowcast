namespace Pillowcast.Tests;

/// <summary>Signing in, browsing and looking after a server.</summary>
public class FlowTest : PlexTest
{
    private PlexServer Server => Assert.Single(App.ConnectedServers);
    private PlexItem Item(string key) => WaitFor(() => Server.Metadata(key));

    [Fact]
    public void SignsInWithAPinAndFindsTheServerAndItsVideoLibraries()
    {
        SignIn();
        Assert.Contains("code=longstrongcode", Assert.Single(Opened));
        Assert.Equal("Test Sleeper", App.User?.DisplayName);
        Assert.Equal(FakePlex.Name, Assert.Single(App.Servers).Name); // The TV player is not a server.
        Assert.Equal(["Movies", "TV Shows"], App.Libraries.Select(l => l.Title));
        // And remembers it.
        App = NewApp();
        App.Bootstrap().Go();
        Until("connecting again", () => App.Phase == Phase.Ready);
        Assert.Equal(2, Fake.Count("/api/v2/pins")); // Created once and checked once: no second sign-in.
    }

    [Fact]
    public void SigningInCanBeCancelled()
    {
        Fake.ApproveOnCheck = 1000;
        App.SignIn().Go();
        Until("the browser", () => App.Phase == Phase.AwaitingApproval);
        Assert.Equal(App.AuthURL, Assert.Single(Opened));
        App.CancelSignIn();
        Pass(5000);
        Assert.Equal(Phase.SignedOut, App.Phase);
        Assert.Empty(Secrets.Values);
    }

    [Fact]
    public void Browsing()
    {
        SignIn();
        var hubs = WaitFor(Server.HomeHubs);
        Assert.True(hubs[0].IsContinueWatching);
        Assert.Equal("Crickets", Assert.Single(hubs[0].Items).Title);
        var (shows, total) = WaitFor(() => Server.LibraryItems("2"));
        Assert.Equal(("Sleepy Hollow Lane", 1), (Assert.Single(shows).Title, total));
        Assert.Equal("Season 1", Assert.Single(WaitFor(() => Server.Children("200"))).Title);
        Assert.Equal(3, WaitFor(() => Server.Children("201")).Count);
        Assert.Equal(2, Item("211").Markers.Count);
        Assert.Equal("The Quiet Harbor", Assert.Single(WaitFor(() => Server.Search("harbor"))).Title);
        Assert.Equal("Wind Down", Assert.Single(WaitFor(Server.Playlists)).Title);
        Assert.Equal(2, WaitFor(() => Server.PlaylistItems("300")).Count);
        Assert.Equal(2, WaitFor(() => Server.ItemsWithActor("1", 501)).Count);
    }

    private void Playing(string what, string key) => Until(what, () => App.Player?.Item?.RatingKey == key);

    [Fact]
    public void PlayOnAShowResumesTheEpisodeInProgress()
    {
        SignIn();
        var show = Item("200");
        App.Play(show).Go();
        Playing("episode 2", "212");
        App.ClosePlayer();
        Until("the last report", () => Fake.Timelines.Any(t => t["state"] == "stopped"));
        Fake.Offsets.Clear();
        Fake.Watched["211"] = true;
        App.Play(show).Go();
        Playing("the first unwatched one", "212");
        App.Play(Assert.Single(WaitFor(Server.Playlists))).Go();
        Playing("the playlist's first video", "100");
        Until("what's next in the playlist", () => Player.NextItem?.RatingKey == "213");
    }

    [Fact]
    public void LinksFindShowsAndTitles()
    {
        SignIn();
        App.Open("pillowcast://play?show=sleepy%20hollow%20lane&sleep=45").Go();
        Playing("the show", "212");
        Assert.Equal(45, Player.SleepTimer.ChosenMinutes);
        App.Open("pillowcast://play?title=Moonlight").Go();
        Playing("the movie", "100");
        App.Open("pillowcast://play?show=Moonlight").Go();
        Until("no such show", () => Notices.Any(n => n.Contains("Couldn't find")));
        App.ClosePlayer();
        // A sleep link with nothing playing waits for the next video.
        App.Open("pillowcast://sleep?minutes=20").Go();
        App.Open("pillowcast://play?title=Moonlight").Go();
        Playing("the movie again", "100");
        Assert.Equal(20, Player.SleepTimer.ChosenMinutes);
    }

    [Fact]
    public void ServerSettingsCanBeReadAndChanged()
    {
        SignIn();
        Assert.True(Server.Owned);
        var settings = WaitFor(Server.Settings);
        Assert.Equal(["FriendlyName", "allowMediaDeletion", "ScannerLowPriority", "TranscoderQuality"], settings.Select(s => s.Id)); // Not the hidden one.
        Assert.True(settings[1].IsOn && settings[2].Advanced);
        Assert.Equal(("2", "Prefer higher quality"), settings[3].Options[^1]);
        Assert.False(settings[3].Accepts("fast"));
        WaitFor(() => Server.ChangeSetting("TranscoderQuality", "2"));
        WaitFor(() => Server.ChangeSetting("FriendlyName", "Attic & Co"));
        Assert.Equal("2", WaitFor(Server.Settings)[^1].Value);
        Assert.Equal("Attic & Co", Fake.Settings["FriendlyName"]);
        Assert.Equal(new PlexSession("abc", "Sleepy Hollow Lane · Crickets", "Robin", "Bedroom TV", "paused"), Assert.Single(WaitFor(Server.Sessions)));
        WaitFor(() => Server.StopSession("abc", "Bedtime"));
        Assert.Equal(1, Fake.Count("GET /status/sessions/terminate?sessionId=abc"));
    }

    [Fact]
    public void RenameDeleteAndScan()
    {
        SignIn();
        var harbor = Item("101");
        WaitFor(() => Server.Edit(harbor, "The Loud Harbor", "Now with gulls."));
        Assert.Equal("The Loud Harbor", Item("101").Title);
        // An item from a list that doesn't say which library it's in.
        WaitFor(() => Server.Edit(new PlexItem { RatingKey = "211", Type = "episode", Title = "x" }, "Porch", ""));
        Assert.Equal(1, Fake.Count("PUT /library/sections/2/all?type=4&id=211"));
        var playlist = Assert.Single(WaitFor(Server.Playlists));
        WaitFor(() => Server.Edit(playlist, "Winding Down", ""));
        Assert.Equal("Winding Down", Assert.Single(WaitFor(Server.Playlists)).Title);

        Assert.Contains("/media/101.mp4", harbor.DeleteWarning());
        Assert.Contains("all 3 episode files", Item("200").DeleteWarning());
        Assert.Contains("stay in your library", playlist.DeleteWarning());

        Fake.Settings["allowMediaDeletion"] = "false";
        Assert.Contains("Allow media deletion", Assert.Throws<PlexException>(() => WaitFor(() => Server.Delete(harbor))).Message);
        Fake.Settings["allowMediaDeletion"] = "true";
        WaitFor(() => Server.Delete(harbor));
        Assert.Equal(["100"], WaitFor(() => Server.LibraryItems("1")).Items.Select(i => i.RatingKey));

        WaitFor(() => Server.Scan("1"));
        WaitFor(() => Server.Scan("1", everything: true));
        WaitFor(() => Server.EmptyTrash("1"));
        WaitFor(() => Server.RefreshMetadata("100"));
        Assert.Equal(
            ["GET /library/sections/1/refresh", "GET /library/sections/1/refresh?force=1", "PUT /library/sections/1/emptyTrash", "PUT /library/metadata/100/refresh"],
            Fake.Requests.TakeLast(4));
    }

    [Fact]
    public void WatchedMarksReachTheServer()
    {
        SignIn();
        var movie = Item("101");
        App.SetWatched(movie, true).Go();
        Until("watched", () => Fake.Scrobbled is ["101"]);
        App.SetWatched(movie, false).Go();
        Until("unwatched", () => Fake.Unscrobbled is ["101"]);
    }

    [Fact]
    public void PlexHomeProfilesWithAndWithoutAPin()
    {
        SignIn();
        Assert.Equal(["Test Sleeper", "Kids"], App.Profiles.Select(p => p.Title));
        var kids = App.Profiles[^1];
        Assert.Throws<PlexException>(() => WaitFor(() => App.SwitchProfile(kids, "0000")));
        WaitFor(() => App.SwitchProfile(kids, "1234"));
        Until("the profile", () => App.Phase == Phase.Ready && App.User?.Title == "Kids");
        Assert.Equal("Kids", App.ActiveProfile?.Title);
        // Still that profile after a restart, and back to the account's own.
        App = NewApp();
        App.Bootstrap().Go();
        Until("connecting again", () => App.Phase == Phase.Ready && App.Profiles.Count > 0);
        Assert.Equal("Kids", App.User?.Title);
        WaitFor(() => App.SwitchProfile(App.Profiles[0], null));
        Until("the account", () => App.Phase == Phase.Ready && App.User?.Title == "Test Sleeper");
    }

    [Fact]
    public void AServerThatStopsAnsweringShowsAsOfflineAndComesBack()
    {
        SignIn();
        Fake.Asleep = true;
        WaitFor(() => App.Reconnect(FakePlex.Machine));
        var offline = Assert.Single(App.OfflineServers);
        Assert.Equal(FakePlex.Name, offline.Name);
        Assert.NotNull(offline.Error);
        App.CameBack().Go();
        Pass(4000);
        Fake.Asleep = false;
        Until("the server coming back", () => App.ConnectedServers.Count > 0);
    }

    [Fact]
    public void SigningOutForgetsTheAccount()
    {
        SignIn();
        App.SignOut();
        Assert.Equal(Phase.SignedOut, App.Phase);
        Assert.Empty(Secrets.Values);
        Assert.Null(App.User);
    }
}
