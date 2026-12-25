using System.Collections.ObjectModel;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Pillowcast.Kit;

namespace Pillowcast;

/// <summary>One library: every title, or its collections.</summary>
public sealed class LibraryData(PlexLibrary library) : Model
{
    public string Sort { get => Get(field); set => Set(ref field, value); } = "titleSort";
    public bool UnwatchedOnly { get => Get(field); set => Set(ref field, value); }
    public bool ShowCollections { get => Get(field); set => Set(ref field, value); }
    public List<PlexItem> Items { get => Get(field); private set => Set(ref field, value); } = [];
    public List<PlexItem>? Collections { get => Get(field); private set => Set(ref field, value); }
    public int Total { get => Get(field); private set => Set(ref field, value); }
    public bool IsLoading { get => Get(field); private set => Set(ref field, value); } = true;
    public string? Error { get => Get(field); private set => Set(ref field, value); }
    public int Attempts { get => Get(field); set => Set(ref field, value); }
    private string? loadedAs;
    private bool loadingMore;
    private int version;

    /// <summary>Loads the first page, or again as much as is showing when only the contents may have changed.</summary>
    public async Task Load(AppModel app)
    {
        var mine = ++version;
        var key = $"{Sort}|{UnwatchedOnly}";
        var again = key == loadedAs;
        if (!again)
        {
            IsLoading = true;
            Items = [];
        }
        var found = await Page(app, 0, again ? Math.Clamp(Items.Count, 90, 400) : 90, mine);
        if (found == null) return;
        Items = found;
        loadedAs = key;
    }

    public async Task More(AppModel app)
    {
        if (IsLoading || loadingMore || Items.Count >= Total) return;
        loadingMore = true;
        if (await Page(app, Items.Count, 90, version) is { Count: > 0 } found) Items = [.. Items, .. found];
        loadingMore = false;
    }

    private async Task<List<PlexItem>?> Page(AppModel app, int start, int size, int mine)
    {
        try
        {
            var server = app.ServerById(library.ServerID) ?? throw new PlexException("The server this is on isn't connected.");
            var (items, total) = await server.LibraryItems(library.Key, Sort, UnwatchedOnly, start, size);
            // The order was changed meanwhile.
            if (mine != version) return null;
            Total = total;
            Error = null;
            IsLoading = false;
            return items;
        }
        catch (PlexException e)
        {
            if (mine != version) return null;
            Error = e.Message;
            IsLoading = false;
            return null;
        }
    }

    public async Task LoadCollections(AppModel app) => Collections = await (app.ServerById(library.ServerID)?.Collections(library.Key) ?? Task.FromResult<List<PlexItem>>([])).OrNull() ?? Collections ?? [];
}

/// <summary>Something a page loads once and shows as a grid.</summary>
public sealed class ListData : Model
{
    public List<PlexItem>? Items { get => Get(field); set => Set(ref field, value); }

    /// <summary>Keeps what's showing when nothing answers.</summary>
    public async Task Load<A>(IEnumerable<A> from, Func<A, Task<List<PlexItem>>> work)
    {
        var answers = await from.Gather(work);
        if (answers.Count > 0 || Items == null) Items = [.. answers.SelectMany(a => a)];
    }
}

public sealed class SearchData : Model
{
    public string Text { get => Get(field); set => Set(ref field, value); } = "";
    public List<PlexItem> Results { get => Get(field); private set => Set(ref field, value); } = [];
    public string Searched { get => Get(field); private set => Set(ref field, value); } = "";
    public bool IsSearching { get => Get(field); private set => Set(ref field, value); }
    private int version;

    public async Task Search(AppModel app)
    {
        var (mine, text) = (++version, Text.Trim());
        if (text == Searched)
        {
            IsSearching = false;
            return;
        }
        await Task.Delay(350);
        if (mine != version) return;
        IsSearching = text.Length > 0;
        List<PlexItem> found = text.Length == 0 ? [] : [.. (await app.ConnectedServers.Gather(s => s.Search(text))).SelectMany(r => r)];
        if (mine != version) return;
        (Results, Searched, IsSearching) = (found, text, false);
    }
}

public static class LibraryScreens
{
    /// <summary>Cards in a grid that fits the window, below a header. Only the ones in view exist.</summary>
    private static ScrollViewer CardGrid<T>(Ui ui, UIElement header, Func<IReadOnlyList<T>> items, Func<T, FrameworkElement> card, Func<UIElement?>? message = null, Action? onEnd = null) where T : class
    {
        const double gap = 16;
        var layout = new UniformGridLayout { MinItemWidth = 150, MinItemHeight = ItemCards.PosterHeight, MinColumnSpacing = gap, MinRowSpacing = 18, ItemsJustification = UniformGridLayoutItemsJustification.Start };
        ObservableCollection<Numbered<T>> shown = [];
        var repeater = new ItemsRepeater { Layout = layout, ItemTemplate = new Cards<T>((item, _) => card(item)), ItemsSource = shown };
        var page = new StackPanel { Children = { header } };
        if (message != null) page.Children.Add(Live(message));
        page.Children.Add(repeater);
        page.Bind(p => p.Padding = new(ui.Padding, 20, ui.Padding, 40));
        var scroll = Scroll(page);
        page.SizeChanged += (_, e) =>
        {
            var width = page.ActualWidth - page.Padding.Left - page.Padding.Right;
            if (width < 100 || e.NewSize.Width == e.PreviousSize.Width) return;
            var smallest = ui.IsNarrow ? 118 : 150;
            var columns = Math.Max(1, Math.Floor((width + gap) / (smallest + gap)));
            // A little less than would fit exactly, so that rounding never costs a column.
            layout.MinItemWidth = Math.Floor((width - gap * (columns - 1)) / columns - 0.5);
            layout.MinItemHeight = layout.MinItemWidth * 1.5 + ItemCards.TitlesHeight;
        };
        new Effect(() =>
        {
            var now = items();
            Effect.Untracked(() =>
            {
                // More of the same is added at the end; anything else starts over.
                if (shown.Count > now.Count || shown.Where((s, i) => !ReferenceEquals(s.Item, now[i])).Any()) shown.Clear();
                for (var i = shown.Count; i < now.Count; i++) shown.Add(new(now[i], i));
            });
        });
        if (onEnd != null)
        {
            void Check()
            {
                if (shown.Count > 0 && scroll.ScrollableHeight - scroll.VerticalOffset < 900) onEnd();
            }
            scroll.ViewChanged += (_, _) => Check();
            repeater.SizeChanged += (_, _) => Check();
        }
        return scroll;
    }

    private static ScrollViewer PosterGrid(Ui ui, UIElement header, Func<IReadOnlyList<PlexItem>> items, Func<UIElement?>? message = null, Action? onEnd = null) =>
        CardGrid(ui, header, items, item => ItemCards.Poster(ui, item), message, onEnd);

    private static readonly (string Key, string Title)[] sorts =
    [
        ("titleSort", "Title"), ("addedAt:desc", "Recently Added"), ("originallyAvailableAt:desc", "Release Date"), ("lastViewedAt:desc", "Recently Watched"), ("audienceRating:desc", "Rating"),
    ];

    public static UIElement Library(Ui ui, Entry entry, PlexLibrary library)
    {
        var app = ui.App;
        var data = entry.Kept(() => new LibraryData(library));
        When(() => (_, _, _, _) = (app.RefreshID, data.Sort, data.UnwatchedOnly, data.Attempts), () => data.Load(app).Go());
        When(() => (_, _) = (app.RefreshID, data.ShowCollections), () =>
        {
            if (data.ShowCollections) data.LoadCollections(app).Go();
        });

        var header = Live(() =>
        {
            var row = Wrap(10, Title(library.Title).Margin(0, 0, 6, 3), app.HasSeveralServers ? Label(app.ServerName(library.ServerID), 14, Theme.Faint) : null,
                Chip("All", !data.ShowCollections, () => data.ShowCollections = false), Chip("Collections", data.ShowCollections, () => data.ShowCollections = true));
            if (!data.ShowCollections)
            {
                var menu = new MenuFlyout();
                foreach (var (key, title) in sorts)
                    menu.Items.Add(new RadioMenuFlyoutItem { Text = title, IsChecked = key == data.Sort }.With(i => i.Click += (_, _) => data.Sort = key));
                Button sort = null!;
                sort = Chip(sorts.First(s => s.Key == data.Sort).Title, false, () => menu.ShowAt(sort), "\uE8CB").Named("Sort");
                row.Children.Add(sort);
                row.Children.Add(Chip("Unwatched", data.UnwatchedOnly, () => data.UnwatchedOnly = !data.UnwatchedOnly));
                if (data.Total > 0) row.Children.Add(Label(Text.Plural(data.Total, "title"), 14, Theme.Faint));
            }
            if (app.ServerById(library.ServerID) is { Owned: true } server) row.Children.Add(ManageButton(ui, library, server));
            return row;
        }).Margin(0, 0, 0, 20);

        return PosterGrid(ui, header, () => data.ShowCollections ? data.Collections ?? [] : data.Items, () => data switch
        {
            { ShowCollections: true, Collections: null } or { ShowCollections: false, IsLoading: true } => Status("Loading…", loading: true),
            { ShowCollections: true, Collections.Count: 0 } => Status("No collections in this library.", Icons.List),
            { ShowCollections: true } => null,
            { Error: { } error, Items.Count: 0 } => Status(error, Icons.Offline, action: "Try Again", onAction: () => data.Attempts++),
            { Items.Count: 0 } => Status(data.UnwatchedOnly ? "You've watched everything here." : "This library is empty.", Icons.Movie),
            _ => null,
        }, () =>
        {
            if (!data.ShowCollections) data.More(app).Go();
        });
    }

    /// <summary>Scan, refresh and empty the trash, for a library on a server you own.</summary>
    private static Button ManageButton(Ui ui, PlexLibrary library, PlexServer server)
    {
        var app = ui.App;
        async Task Run(string success, Func<Task> work)
        {
            if (await app.Attempt(work, success)) app.Refresh();
        }
        var menu = new MenuFlyout();
        void Item(string text, string icon, Action click) => menu.Items.Add(new MenuFlyoutItem { Text = text, Icon = Icon(icon, 16) }.With(i => i.Click += (_, _) => click()));
        Item("Scan Library Files", Icons.Search, () => Run($"Plex is looking for new files in {library.Title}.", () => server.Scan(library.Key)).Go());
        Item("Refresh All Metadata", Icons.Sync, () => Run($"Plex is getting fresh details for everything in {library.Title}. A big library can take a while.", () => server.Scan(library.Key, everything: true)).Go());
        Item("Empty Trash…", Icons.Delete, () => ui.Confirm($"Empty the trash in {library.Title}?", "Plex forgets items whose files are missing. If a drive is only unplugged, connect it first.", "Empty Trash",
            () => Run("The trash is empty.", () => server.EmptyTrash(library.Key)).Go()));
        Button button = null!;
        button = IconButton("Manage library", Icons.More, () => menu.ShowAt(button), 15);
        return button;
    }

    /// <summary>Video playlists from every server.</summary>
    public static UIElement Playlists(Ui ui, Entry entry)
    {
        var app = ui.App;
        var data = entry.Kept(() => new ListData());
        When(() => _ = app.RefreshID, () => data.Load(app.ConnectedServers, s => s.Playlists()).Go());
        return PosterGrid(ui, Title("Playlists").Margin(0, 0, 0, 20), () => data.Items ?? [], () => data.Items switch
        {
            null => Status("Loading…", loading: true),
            { Count: 0 } => Status("No video playlists yet. Make one in Plex.", Icons.List),
            _ => null,
        });
    }

    /// <summary>Everything on a server with this actor in it.</summary>
    public static FrameworkElement Person(Ui ui, Entry entry, PlexRole role, string serverID)
    {
        var app = ui.App;
        var data = entry.Kept(() => new ListData());
        async Task Load()
        {
            if (app.ServerById(serverID) is { } server && role.TagID is { } tag)
            {
                await data.Load(app.Libraries.Where(l => l.ServerID == serverID), l => server.ItemsWithActor(l.Key, tag));
                data.Items = [.. data.Items!.OrderByDescending(i => i.Year ?? 0)];
            }
            else data.Items ??= [];
        }
        When(() => _ = app.RefreshID, () => Load().Go());
        var header = Row(20,
            Picture(app.ServerById(serverID)?.ImageURL(role.Thumb, 240, 240), 48).Size(96, 96),
            Label("", 17).Bind(t => t.Text = data.Items switch { null => "", { Count: 0 } => $"Nothing with {role.Name} in your libraries.", var found => $"{found.Count} in your libraries" })).Margin(0, 0, 0, 24);
        return PosterGrid(ui, header, () => data.Items ?? [], () => data.Items == null ? Status("Loading…", loading: true) : null);
    }

    /// <summary>Searches every connected server at once.</summary>
    public static UIElement Search(Ui ui, Entry entry)
    {
        var app = ui.App;
        var data = entry.Kept(() => new SearchData());
        var field = new TextBox { PlaceholderText = "Movies, shows and episodes", FontSize = 16, Padding = new(16, 10, 40, 11), CornerRadius = new(10), Text = data.Text }.Named("Search");
        field.TextChanged += (_, _) => data.Text = field.Text;
        field.Loaded += (_, _) =>
        {
            if (field.Text.Length == 0) field.Focus(FocusState.Programmatic);
        };
        When(() => _ = data.Text, () => data.Search(app).Go());
        var ring = Live(() => data.IsSearching ? Ring(18).At(HorizontalAlignment.Right, VerticalAlignment.Center).Margin(0, 0, 44, 0) : null).With(g => g.IsHitTestVisible = false);
        return PosterGrid(ui, Layers(field, ring).Margin(0, 0, 0, 24), () => data.Results,
            () => data is { Results.Count: 0, Searched.Length: > 0, IsSearching: false } ? Status($"Nothing found for “{data.Searched}”.", Icons.Search) : null);
    }

    /// <summary>Comfort shows to fall asleep to: random episodes, played privately, with a sleep timer.</summary>
    public static UIElement Mix(Ui ui)
    {
        var app = ui.App;
        var header = Column(0,
            Title("Sleep Mix"),
            Label("Random episodes from a few comfort shows, so you don't have to choose at bedtime. They play privately, so your watch history and Continue Watching stay as they are.", 14, Theme.Subtle).Margin(0, 6, 0, 20),
            Primary("Start the Sleep Mix", Icons.Moon, () => app.Play(PlayRequest.Mix(Prefs.Int(Prefs.MixMinutes)))).Bind(b => b.IsEnabled = SleepMix.Shared.Shows.Count > 0),
            Box(Column(0,
                ChoiceRow("Sleep timer", () => Prefs.Int(Prefs.MixMinutes), [(0, "None"), .. SleepTimer.Presets.Select(m => (m, Text.Minutes(m)))], m => Prefs.Set(Prefs.MixMinutes, m)),
                PrefToggle("Only episodes you've seen", Prefs.MixWatchedOnly, "No spoilers, and nothing new to stay awake for. Shows you haven't watched yet play any episode."),
                Live(() => SleepMix.Shared.Blocked.Count is var n and > 0
                    ? ListRow($"{Text.Plural(n, "episode")} left out", icon: Icons.Block, trailing: new HyperlinkButton { Content = "Let them back in" }.With(b => b.Click += (_, _) => SleepMix.Shared.ClearBlocked())) : null)), Theme.Card, 12).Margin(0, 20, 0, 24));
        header.MaxWidth = 820;
        header.HorizontalAlignment = HorizontalAlignment.Left;
        return CardGrid(ui, header, () => SleepMix.Shared.Shows, show =>
        {
            var picture = Picture(app.ServerById(show.ServerID)?.ImageURL(show.Thumb, 300, 450), 11);
            picture.Children.Add(Box(Icon(Icons.Close, 11), Theme.Argb(0xAA000000), 13, 7, 7).At(HorizontalAlignment.Right, VerticalAlignment.Top).Margin(6, 6, 6, 6));
            var button = Press(Column(8, Shape.Poster(picture), Label(show.Title, 14, lines: 1)), $"Remove {show.Title}", () => SleepMix.Shared.Remove(show), 11, grow: 1.03);
            ToolTipService.SetToolTip(button, "Take out of the Sleep Mix");
            return button;
        }, () => SleepMix.Shared.Shows.Count == 0 ? Status("Your Sleep Mix is empty.\nOpen a show you like falling asleep to and choose “Add to Sleep Mix”.", Icons.Moon) : null);
    }
}
