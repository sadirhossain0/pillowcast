using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Pillowcast.Kit;

namespace Pillowcast;

public sealed class ServerData : Model
{
    public List<PlexSetting>? Settings { get => Get(field); set => Set(ref field, value); }
    public List<PlexSession> Sessions { get => Get(field); set => Set(ref field, value); } = [];
    public string? Error { get => Get(field); set => Set(ref field, value); }
    public string Words { get => Get(field); set => Set(ref field, value); } = "";
    public bool Advanced { get => Get(field); set => Set(ref field, value); }
}

public static class SettingsScreens
{
    public static FrameworkElement GoToSleepTimer(string title) => ChoiceRow(title, () => Prefs.Int(Prefs.GoToSleepMinutes), [.. GoToSleep.TimerChoices.Select(m => (m, m == 0 ? "None" : $"{m} minutes"))], m => Prefs.Set(Prefs.GoToSleepMinutes, m));
    public static FrameworkElement FadeLength() => ChoiceRow("Fade over the last", () => Prefs.Int(Prefs.SleepFadeMinutes), [.. SleepTimer.FadeChoices.Select(m => (m, Text.Plural(m, "minute")))], m => Prefs.Set(Prefs.SleepFadeMinutes, m));

    private static Button Small(string text, Action click, bool accent = false) => new Button { Content = text, VerticalAlignment = VerticalAlignment.Center }.With(b =>
    {
        if (accent) b.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        b.Click += (_, _) => click();
    });

    public static UIElement Settings(Ui ui)
    {
        var app = ui.App;
        var updater = ui.Updater;
        var page = Column(0,
            Title("Settings"),
            Section("Look", ChoiceRow("Look", () => Look.Current, [.. Look.All.Select(l => (l, l.Title))], l => Prefs.Set(Prefs.Look, l.Key))),
            Section("Account", Live(() => Account(ui))),
            Section("Playback",
                ChoiceRow("Streaming quality", () => StreamQuality.Current, [.. StreamQuality.All.Select(q => (q, q.Title))], q => Prefs.Set(Prefs.Quality, q.Key)),
                PrefToggle("Play the next episode automatically", Prefs.Autoplay),
                PrefToggle("Skip intros automatically", Prefs.AutoSkipIntro, "When your server has detected them (a Plex Pass feature)."),
                PrefToggle("Skip credits automatically", Prefs.AutoSkipCredits, "Credits music is often loud. Goes on to the next episode only when autoplay or a sleep timer would."),
                PrefToggle("Use the graphics card for video", Prefs.HardwareVideo, "Turn this off if videos stay black or never start. Applies to the next video."),
                ChoiceRow("Subtitle size", () => Prefs.Int(Prefs.SubtitleSize), [(75, "Small"), (100, "Medium"), (125, "Large"), (150, "Larger"), (200, "Huge")], s => Prefs.Set(Prefs.SubtitleSize, s)),
                ChoiceRow("Behind subtitles", () => Prefs.String(Prefs.SubtitleBackground), [("shadow", "A soft shadow"), ("box", "A dark box"), ("none", "Nothing")], s => Prefs.Set(Prefs.SubtitleBackground, s))),
            Section("Go to Sleep",
                GoToSleepTimer("Sleep timer"),
                PrefToggle("Start with the screen dimmed", Prefs.GoToSleepDims, "The Go to Sleep button on Home plays your Sleep Mix, or what you were last watching if the mix is empty."),
                Live(Stats)),
            Section("Bedtime",
                PrefToggle("Fade the sound out before the sleep timer ends", Prefs.SleepFade),
                FadeLength(),
                PrefToggle("Turn subtitles off when a sleep timer starts", Prefs.HideSubtitles),
                ChoiceRow("When the sleep timer ends", () => SleepEndAction.Current, [.. SleepEndAction.All.Select(a => (a, a.Title))], a => Prefs.Set(Prefs.SleepAction, a.Key)),
                ChoiceRow("Ask “Still watching?”", () => StillWatching.Minutes, [.. StillWatching.Choices.Select(m => (m, StillWatching.Title(m)))], m => Prefs.Set(Prefs.StillWatching, m)),
                PrefToggle("Bedtime look", Prefs.BedtimeLook, "The picture slowly dims and warms as the sleep timer runs out."),
                ChoiceRow("Episodes that play while you sleep", () => SleptThroughMode.Current, [.. SleptThroughMode.All.Select(m => (m, m.Title))], m => Prefs.Set(Prefs.SleptThrough, m.Key))),
            Section("Windows",
                PrefToggle("Keep the player on top of other windows", Prefs.KeepOnTop),
                ChoiceRow("Mini player see-through", () => Prefs.Double(Prefs.MiniOpacity), [.. WindowModes.Opacities.Select(o => (o, o == 1 ? "Solid" : $"{Math.Round((1 - o) * 100)}% see-through"))], o => Prefs.Set(Prefs.MiniOpacity, o))),
            Section("Updates",
                PrefToggle("Update automatically", Prefs.AutoUpdate, "Downloads new versions in the background and installs them when Pillowcast restarts."),
                Live(() => ListRow($"Version {PlexIdentity.Version}", updater.Status,
                    trailing: updater.Phase == UpdatePhase.Ready ? Small("Restart to Update", updater.Install, accent: true) : Small("Check Now", () => updater.Check().Go()).With(b => b.IsEnabled = !updater.IsBusy)))),
            Section("Links",
                ListRow("pillowcast:// links", "Start Pillowcast from shortcuts, scripts or another app:\npillowcast://play?show=Friends&sleep=45\npillowcast://sleep?minutes=30   ·   pillowcast://mix   ·   pillowcast://pause", Icons.Link)),
            Label($"Pillowcast {PlexIdentity.Version}. Not made by or connected with Plex, Inc.", 13, Theme.Faint).Margin(0, 24, 0, 0));
        (page.MaxWidth, page.HorizontalAlignment) = (860, HorizontalAlignment.Left);
        // As wide as there's room for: on its own it would only be as wide as its words.
        page.Bind(p => p.Width = Math.Min(860, Math.Max(200, ui.Width - (Look.Current == Look.Sidebar ? ui.IsNarrow ? 64 : 244 : 0) - 2 * ui.Padding - 40)));
        return Scroll(page.Bind(p => p.Margin = new(ui.Padding, 20, ui.Padding, 48)));
    }

    private static StackPanel Account(Ui ui)
    {
        var app = ui.App;
        var rows = Column(0,
            ListRow(app.User?.DisplayName ?? "Plex account", Text.Join("  ·  ", app.ActiveProfile is { } p ? $"Profile: {p.Title}" : null, $"{app.ConnectedServers.Count} of {Text.Plural(app.Servers.Count, "server")} connected"), Icons.Person),
            app.Profiles.Count > 1 ? ListRow("Switch Profile", icon: Icons.People, click: ui.ShowProfiles) : null);
        foreach (var server in app.Servers)
            rows.Children.Add(ListRow(server.Name, server.Connection is { } c ? c.IsLocal ? "On your network" : "Remote" : server.Error ?? "Connecting…",
                trailing: Row(12, !server.IsOnline && !server.IsConnecting ? Small("Retry", () => app.Reconnect(server.Id).Go()) : null, Shell.ServerDot(server))));
        foreach (var server in app.ConnectedServers.Where(s => s.Owned))
            rows.Children.Add(ListRow(app.HasSeveralServers ? $"Server Settings: {server.Name}" : "Server Settings", "Everything the Plex server can be set to do, and what's playing on it", Icons.Server, Icon(Icons.Right, 12, Theme.Subtle), () => ui.Push(new Page.ServerPage(server))));
        rows.Children.Add(ListRow("Sign Out", icon: Icons.SignOut, click: () => ui.Confirm("Sign out of Plex?", "You can sign in again at any time.", "Sign Out", () =>
        {
            ui.GoTo(Page.Home);
            app.SignOut();
        }, danger: false)));
        return rows;
    }

    private static FrameworkElement Stats()
    {
        var stats = SleepStats.Shared;
        var nights = stats.Nights.Count;
        return ListRow(stats.Sentence ?? "Learning how long you take to fall asleep",
            nights < SleepStats.Enough ? $"After {SleepStats.Enough} nights that end with the sleep timer, Home suggests a timer length. {nights} so far. Kept on this device only."
                : $"From your last {Math.Min(nights, 30)} nights that ended with the sleep timer. Kept on this device only.",
            Icons.Chart, nights == 0 ? null : Small("Forget", stats.Clear));
    }

    /// <summary>What's playing on a server you own, and all of the server's own settings.</summary>
    public static FrameworkElement Server(Ui ui, Entry entry, PlexServer server)
    {
        var app = ui.App;
        var data = entry.Kept(() => new ServerData());

        async Task Load()
        {
            data.Error = null;
            try { data.Settings = await server.Settings(); }
            catch (PlexException e) { data.Error = e.Message; }
        }
        Load().Go();

        var here = new CancellationTokenSource();
        Effect.OnCleanup(here.Cancel);
        async Task WatchSessions()
        {
            while (true)
            {
                if (await server.Sessions().OrNull() is { } now) data.Sessions = now;
                await Time.Delay(10_000, here.Token);
            }
        }
        WatchSessions().Go();

        async Task Change(PlexSetting setting, string value)
        {
            if (!setting.Accepts(value)) app.Say($"“{setting.Title}” has to be a number.");
            else if (await app.Attempt(() => server.ChangeSetting(setting.Id, value)))
            {
                data.Settings = data.Settings?.Select(s => s.Id == setting.Id ? s with { Value = value } : s).ToList();
                return;
            }
            // Puts the switch or choice back to what the server has.
            data.Settings = data.Settings?.Select(s => s.Id == setting.Id ? s with { } : s).ToList();
        }

        async Task Stop(PlexSession session)
        {
            if (session.SessionID is not { } id)
            {
                app.Say("This player can't be stopped from here.");
                return;
            }
            try
            {
                await server.StopSession(id, "Stopped by the server's owner.");
                data.Sessions = [.. data.Sessions.Where(s => s != session)];
            }
            catch (PlexException) { app.Say("Couldn't stop it. Stopping other players needs Plex Pass."); }
        }

        FrameworkElement Setting(PlexSetting s) => s.Type == "bool" ? ToggleRow(s.Title, () => s.IsOn, on => Change(s, on ? "true" : "false").Go(), s.Summary)
            : s.Options.Count > 0 ? ChoiceRow(s.Title, () => s.Value, s.Options, v => Change(s, v).Go(), s.Summary)
            : ListRow(s.Title, Text.Join("\n", s.Summary, s.Value.Length > 0 ? s.Value : "Not set"), trailing: Icon(Icons.Edit, 14, Theme.Subtle), click: () => ui.AskForText(s.Title, s.Value, "Save", v =>
            {
                if (v != s.Value) Change(s, v).Go();
            }));

        var search = new TextBox { PlaceholderText = "Find a setting", Text = data.Words, Margin = new(0, 12, 0, 8) }.Named("Find a setting");
        search.TextChanged += (_, _) => data.Words = search.Text.Trim();

        var shown = Live(() =>
        {
            var words = data.Words;
            var page = new StackPanel();
            if (data.Error is { } error) return Status(error, Icons.Offline, action: "Try Again", onAction: () => Load().Go());
            if (data.Settings is not { } settings) return Status("Loading…", loading: true);
            var groups = settings.Where(s => words.Length == 0 ? data.Advanced || !s.Advanced : s.Matches(words)).GroupBy(s => s.GroupTitle).ToList();
            foreach (var group in groups) page.Children.Add(Section(group.Key, [.. group.Select(Setting)]));
            if (groups.Count == 0) page.Children.Add(ListRow("No settings match."));
            return page;
        });
        var content = Column(0,
            Label("These belong to the Plex server itself, so a change affects everyone who uses it.", 14, Theme.Subtle),
            search,
            ToggleRow("Show advanced settings", () => data.Advanced, on => data.Advanced = on),
            Live(() =>
            {
                if (data.Words.Length > 0) return null;
                var rows = data.Sessions.Select(s => ListRow(s.Title, $"{s.User} on {s.Player}{(s.State == "paused" ? ", paused" : "")}", trailing: Small("Stop", () => Stop(s).Go())));
                return Section("Playing Now", data.Sessions.Count == 0 ? [ListRow("Nothing is playing on this server.")] : [.. rows]);
            }),
            shown);
        content.HorizontalAlignment = HorizontalAlignment.Left;
        content.Bind(c => c.Width = Math.Min(860, Math.Max(200, ui.Width - 2 * ui.Padding - 40)));
        return Scroll(content.Bind(c => c.Margin = new(ui.Padding, 6, ui.Padding, 48)));
    }
}
