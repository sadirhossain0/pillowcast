using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Pillowcast.Kit;

namespace Pillowcast;

public static class Dialogs
{
    /// <summary>Asks before something that can't be undone. Enter chooses the safe answer.</summary>
    public static void Confirm(this Ui ui, string title, string text, string action, Action confirmed, bool danger = true) =>
        ui.Show(title, () => Label(text, 14.5), action, () =>
        {
            confirmed();
            return Task.FromResult(true);
        }, danger: danger, closeFirst: true).Go();

    /// <summary>One line of text.</summary>
    public static void AskForText(this Ui ui, string title, string value, string action, Action<string> done)
    {
        var box = new TextBox { Text = value, MinWidth = 340 }.Named(title);
        ui.Show(title, () => box, action, () =>
        {
            done(box.Text);
            return Task.FromResult(true);
        }).Go();
    }

    // Looking after what's on a server you own

    /// <summary>Edit, refresh and delete, for an item on a server you own. <paramref name="deleted"/> runs once it's gone.</summary>
    public static void ShowManageItem(this Ui ui, PlexItem item, Action? deleted = null)
    {
        var app = ui.App;
        if (app.ServerFor(item) is not { Owned: true } server || !item.CanBeManaged()) return;
        void Run(string success, Func<Task> work)
        {
            ui.CloseDialog();
            app.Attempt(work, success).Go();
        }
        async Task Delete()
        {
            if (!await app.Attempt(() => server.Delete(item), $"“{item.CardTitle}” was deleted.")) return;
            deleted?.Invoke();
            app.Refresh();
        }
        var details = !item.IsPlaylist && !item.IsCollection;
        ui.Show(item.CardTitle, () => Column(0,
            ListRow("Edit Title and Summary", icon: Icons.Edit, click: () => Edit(ui, item, server)),
            details ? ListRow("Refresh Metadata", icon: Icons.Sync, click: () => Run($"Plex is getting fresh details for “{item.Title}”. They'll show up in a moment.", () => server.RefreshMetadata(item.RatingKey))) : null,
            details ? ListRow("Analyze", icon: Icons.Chart, click: () => Run($"Plex is analyzing “{item.Title}”.", () => server.Analyze(item.RatingKey))) : null,
            ListRow("Delete…", icon: Icons.Delete, color: Theme.Offline, click: () => ui.Confirm($"Delete “{item.CardTitle}”?", item.DeleteWarning(), "Delete", () => Delete().Go()))).With(c => c.MinWidth = 380), close: "Close").Go();
    }

    private static void Edit(Ui ui, PlexItem item, PlexServer server)
    {
        var title = new TextBox { Header = "Title", Text = item.Title }.Named("Title");
        var summary = new TextBox { Header = "Summary", Text = item.Summary ?? "", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 170 }.Named("Summary");
        var problem = Label("", 14, Theme.Offline).With(t => t.Visibility = Visibility.Collapsed);
        bool Say(string text)
        {
            (problem.Text, problem.Visibility) = (text, Visibility.Visible);
            return false;
        }
        ui.Show($"Edit “{item.Title}”", () => Column(14, title, summary,
            Label(item.IsPlaylist ? "Everyone who can see this playlist sees the change." : "This changes what Plex shows, for everyone who uses the server. The file on disk keeps its name.", 13, Theme.Subtle),
            problem).With(c => c.Width = 460), "Save", async () =>
        {
            if (string.IsNullOrWhiteSpace(title.Text)) return Say("It needs a title.");
            // The box ends lines its own way.
            try { await server.Edit(item, title.Text.Trim(), summary.Text.Replace("\r\n", "\n").Replace('\r', '\n')); }
            catch (PlexException e) { return Say(e.Message); }
            ui.App.Refresh();
            return true;
        }).Go();
    }

    // Plex Home

    /// <summary>Who's watching, with PINs for protected profiles.</summary>
    public static void ShowProfiles(this Ui ui) => ui.Show("Who's watching?", () =>
    {
        var app = ui.App;
        var people = Wrap(22);
        foreach (var profile in app.Profiles)
        {
            var active = profile.Uuid == app.ActiveProfile?.Uuid;
            var picture = new Border { Child = Picture(profile.Thumb, 40, new Border { Background = Look.Current.Accent.Fade(0.22).Brush(), Child = Label(profile.Title.Length > 0 ? profile.Title[..1] : "", 30).Middle() }), Padding = new(3), CornerRadius = new(43), Width = 86, Height = 86, Background = (active ? Look.Current.Accent : Theme.Clear).Brush() };
            people.Children.Add(Press(Column(8, picture, Row(5, profile.IsProtected ? Icon(Icons.Lock, 12, Theme.Subtle).Named("Needs a PIN") : null, Label(profile.Title, 14, lines: 1)).With(r => r.HorizontalAlignment = HorizontalAlignment.Center)),
                profile.Title, () => SwitchTo(ui, profile), 12, grow: 1.04).With(b => b.Width = 100));
        }
        return people.With(p => (p.MinWidth, p.Margin) = (300, new(6)));
    }, close: "Close").Go();

    private static void SwitchTo(Ui ui, PlexHomeUser profile)
    {
        async Task<bool> Go(string? pin)
        {
            var switched = await ui.App.Attempt(() => ui.App.SwitchProfile(profile, pin));
            if (switched) ui.GoTo(Page.Home);
            return switched;
        }
        if (!profile.IsProtected)
        {
            ui.CloseDialog();
            Go(null).Go();
            return;
        }
        var pin = new PasswordBox { MaxLength = 4, MinWidth = 260, PlaceholderText = "4 digits" }.Named("PIN");
        ui.Show($"PIN for {profile.Title}", () => pin, "Switch", () => Go(pin.Password)).Go();
    }

    // First night

    /// <summary>Shown once after signing in: the few bedtime choices that matter most. All of them are in Settings too.</summary>
    public static void ShowBedtimeSetup(this Ui ui) => ui.Show("Set up bedtime", () => Column(4,
        Label("You can change these any time in Settings.", 14, Theme.Subtle),
        SettingsScreens.GoToSleepTimer("Go to Sleep starts a sleep timer of"),
        PrefToggle("Start Go to Sleep with the screen dimmed", Prefs.GoToSleepDims),
        PrefToggle("Fade the sound out as the timer runs out", Prefs.SleepFade),
        Live(() => Prefs.Bool(Prefs.SleepFade) ? SettingsScreens.FadeLength() : null),
        PrefToggle("Turn subtitles off when a sleep timer starts", Prefs.HideSubtitles),
        Label("Tip: add comfort shows to your Sleep Mix, and Go to Sleep plays them at random.", 13, Theme.Subtle).Margin(0, 8, 0, 0)), close: "Done").Go();

    /// <summary>The release's notes from GitHub.</summary>
    public static void ShowReleaseNotes(this Ui ui, string version, string notes) => ui.Show($"What's new in {version}", () =>
    {
        var lines = new StackPanel { Spacing = 6 };
        foreach (var (text, heading) in Updater.NoteLines(notes)) lines.Children.Add(Label(text, heading ? 15.5 : 14, weight: heading ? Theme.Bold : null));
        return lines;
    }, close: "Close").Go();
}
