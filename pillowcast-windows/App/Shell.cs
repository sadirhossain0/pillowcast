using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using static Pillowcast.Kit;

namespace Pillowcast;

/// <summary>Browsing: the sidebar or top bar, and the page that's open.</summary>
public sealed class Shell
{
    private readonly Ui ui;
    private AppModel App => ui.App;
    private readonly Dictionary<Entry, (UIElement View, Effect Life)> open = [];
    public UIElement View { get; }

    public Shell(Ui ui)
    {
        this.ui = ui;
        var look = Look.Current;
        var pages = new Grid();
        // Pages under the one in front stay as they are, with their place in the list.
        new Effect(() =>
        {
            var stack = ui.Stack;
            foreach (var gone in open.Keys.Except(stack).ToList())
            {
                pages.Children.Remove(open[gone].View);
                open[gone].Life.Dispose();
                open.Remove(gone);
            }
            foreach (var entry in stack)
            {
                if (!open.ContainsKey(entry))
                {
                    UIElement view = null!;
                    var life = Effect.Root(() => view = Build(entry));
                    open[entry] = (view, life);
                    pages.Children.Add(view);
                }
                open[entry].View.Visibility = Shown(entry == stack[^1]);
            }
        });
        Effect.OnCleanup(() =>
        {
            foreach (var (_, life) in open.Values) life.Dispose();
        });

        var bar = Live(() => ui.Stack.Count > 1 ? null : look == Look.Sidebar ? Sidebar() : TopBar());
        View = Layers(
            look == Look.Sidebar ? Columns(0, (bar, 0), (pages, 1)) : Rows((bar, 0), (pages, 1)),
            Live(UpdateCard));

        // Once, after signing in: choose how bedtime works.
        if (Effect.Untracked(() => Prefs.Bool(Prefs.DidBedtimeSetup))) return;
        ((FrameworkElement)View).Loaded += (_, _) =>
        {
            if (Prefs.Bool(Prefs.DidBedtimeSetup)) return;
            Prefs.Set(Prefs.DidBedtimeSetup, true);
            ui.ShowBedtimeSetup();
        };
    }

    private UIElement Build(Entry entry) => entry.Page switch
    {
        Page.HomePage => HomeScreen.Build(ui, entry),
        Page.SearchPage => LibraryScreens.Search(ui, entry),
        Page.MixPage => LibraryScreens.Mix(ui),
        Page.PlaylistsPage => LibraryScreens.Playlists(ui, entry),
        Page.SettingsPage => SettingsScreens.Settings(ui),
        Page.LibraryPage p => LibraryScreens.Library(ui, entry, p.Library),
        Page.DetailPage p => DetailScreen.Build(ui, entry, p.Item),
        Page.PersonPage p => Rows((BackBar(p.Title), 0), (LibraryScreens.Person(ui, entry, p.Role, p.ServerID), 1)),
        Page.ServerPage p => Rows((BackBar(p.Title), 0), (SettingsScreens.Server(ui, entry, p.Server), 1)),
        _ => throw new NotSupportedException(),
    };

    private StackPanel BackBar(string title) => Row(10, IconButton("Back", Icons.Back, () => ui.Back()), Label(title, 20, weight: Theme.Bold, lines: 1)).With(r => r.Padding = new(12, 10, 12, 6));

    /// <summary>In a narrow window, only the symbols.</summary>
    private Button SideItem(string icon, string label, bool active, Action click)
    {
        var accent = Look.Current.Accent;
        var text = Label(label, 14.5, active ? Theme.White : Theme.Argb(0xDDFFFFFF), active ? Theme.Bold : Theme.Medium, 1).With(t => t.VerticalAlignment = VerticalAlignment.Center);
        var row = Columns(14, (Icon(icon, 17, active ? accent : Theme.Subtle), 0), (ui.IsNarrow ? null : text, 1));
        row.Padding = new(14, 10, 12, 11);
        var button = Press(row, label, click, 9, (active ? accent.Fade(0.16) : Theme.Clear).Brush(), (active ? accent.Fade(0.24) : Theme.Card).Brush());
        button.HorizontalAlignment = HorizontalAlignment.Stretch;
        if (ui.IsNarrow) ToolTipService.SetToolTip(button, label);
        AutomationProperties.SetItemStatus(button, active ? "Open" : "");
        return button;
    }

    private Button PageItem(Page page, string icon) => SideItem(icon, page.Title, ui.Main.Key == page.Key, () => ui.GoTo(page));
    private static string IconFor(PlexLibrary library) => library.Type == "show" ? Icons.Tv : Icons.Movie;

    public static UIElement ServerDot(ServerState state) => state.IsConnecting ? Ring(12)
        : new Border { Width = 8, Height = 8, CornerRadius = new(4), Background = (state.IsOnline ? Theme.Online : Theme.Offline).Brush(), VerticalAlignment = VerticalAlignment.Center }.Named(state.IsOnline ? "Online" : "Offline");

    private Grid Sidebar()
    {
        var narrow = ui.IsNarrow;
        var list = Column(3, PageItem(Page.Home, Icons.Home), PageItem(Page.Search, Icons.Search), PageItem(Page.Mix, Icons.Moon), PageItem(Page.Playlists, Icons.List));
        foreach (var server in App.Servers)
        {
            list.Children.Add(narrow ? new Border { Child = ServerDot(server), Padding = new(0, 16, 0, 6), HorizontalAlignment = HorizontalAlignment.Center }.With(b => ToolTipService.SetToolTip(b, server.Name))
                : Columns(8, (Label(server.Name, 13, Theme.Subtle, Theme.Bold, 1), 1), (ServerDot(server), 0)).With(g => g.Padding = new(14, 18, 14, 5)));
            if (!server.IsOnline && !server.IsConnecting) list.Children.Add(SideItem(Icons.Refresh, "Try Again", false, () => App.Reconnect(server.Id).Go()));
            foreach (var library in server.Libraries) list.Children.Add(PageItem(new Page.LibraryPage(library), IconFor(library)));
        }
        var bar = Rows(
            (Row(12, Logo(32), narrow ? null : Label("Pillowcast", 19, weight: Theme.Heavy, lines: 1)).With(r => r.Padding = new(narrow ? 16 : 20, 20, 12, 16)), 0),
            (Scroll(list).With(s => s.Padding = new(10, 0, 10, 0)), 1),
            (Column(3,
                App.Profiles.Count > 1 ? SideItem(Icons.Person, App.ActiveProfile?.Title ?? "Profiles", false, ui.ShowProfiles) : null,
                PageItem(Page.Settings, Icons.Settings)).With(c => c.Padding = new(10)), 0));
        bar.Width = narrow ? 64 : 244;
        bar.Background = Look.Current.Bar.Brush();
        return bar;
    }

    /// <summary>The Top 10 and Ember looks: everything the sidebar has, along the top.</summary>
    private Grid TopBar()
    {
        var look = Look.Current;
        var pills = look == Look.Ember;
        Button Item(Page page, string? label = null)
        {
            var active = ui.Main.Key == page.Key;
            var color = pills && active ? Theme.Black : active ? Theme.White : Theme.Argb(0xCCFFFFFF);
            var button = Press(Label(label ?? page.Title, 14.5, color, active ? Theme.Heavy : Theme.SemiBold, 1), label ?? page.Title, () => ui.GoTo(page), 19,
                (!pills ? Theme.Clear : active ? look.Accent : look.Surface).Brush(), pills && active ? look.Glow.Brush() : Theme.Hover.Brush());
            button.Padding = new(pills ? 18 : 12, 8, pills ? 18 : 12, 10);
            AutomationProperties.SetItemStatus(button, active ? "Open" : "");
            return button;
        }
        var tabs = Row(pills ? 9 : 3, Item(Page.Home));
        foreach (var server in App.Servers)
            foreach (var library in server.Libraries)
                tabs.Children.Add(Item(new Page.LibraryPage(library), App.HasSeveralServers ? $"{library.Title} · {server.Name}" : library.Title));
        tabs.Children.Add(Item(Page.Mix));
        tabs.Children.Add(Item(Page.Playlists));
        tabs.Padding = new(4);
        var bar = Columns(12,
            (Logo(32), 0),
            (ui.IsNarrow ? null : Label("Pillowcast", 19, weight: Theme.Heavy).With(t => t.VerticalAlignment = VerticalAlignment.Center), 0),
            (new ScrollViewer { Content = tabs, HorizontalScrollMode = ScrollMode.Enabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollMode = ScrollMode.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalAlignment = VerticalAlignment.Center }, 1),
            (IconButton("Search", Icons.Search, () => ui.GoTo(Page.Search)), 0),
            (App.Profiles.Count > 1 ? IconButton(App.ActiveProfile?.Title ?? "Profiles", Icons.Person, ui.ShowProfiles) : null, 0),
            (IconButton("Settings", Icons.Settings, () => ui.GoTo(Page.Settings)), 0));
        (bar.Height, bar.Padding) = (68, new(ui.Padding, 0, ui.Padding, 0));
        return bar;
    }

    private string? dismissed;
    private readonly State<int> dismissals = new(0);

    /// <summary>A small card in the corner once a downloaded update is ready.</summary>
    private Border? UpdateCard()
    {
        _ = dismissals.Value;
        var updater = ui.Updater;
        if (updater is not { Phase: UpdatePhase.Ready, Ready: { } release } || release.Version == dismissed) return null;
        var card = Box(Column(10,
            Columns(12,
                (Icon(Icons.Download, 24, Look.Current.Accent), 0),
                (Column(2, Label($"Pillowcast {release.Version} is ready", 15, weight: Theme.Bold), Label("It takes a few seconds.", 13, Theme.Subtle)), 1),
                (IconButton("Hide until next time", Icons.Close, () =>
                {
                    dismissed = release.Version;
                    dismissals.Value++;
                }, 12), 0)),
            Row(10, Primary("Restart to Update", Icons.Restart, updater.Install),
                release.Notes is { } notes ? Secondary("What's New", null, () => ui.ShowReleaseNotes(release.Version, notes)) : null)), Look.Current.Surface, 14, 16, 14);
        (card.MaxWidth, card.BorderBrush, card.BorderThickness) = (440, Theme.Hover.Brush(), new(1));
        return card.At(HorizontalAlignment.Right, VerticalAlignment.Bottom).Margin(20, 20, 20, 20);
    }
}
