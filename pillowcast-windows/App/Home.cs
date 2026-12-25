using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Pillowcast.Kit;

namespace Pillowcast;

/// <summary>Continue Watching from every server, then each server's own rows.</summary>
public sealed class HomeData : Model
{
    public List<PlexItem> ContinueWatching { get => Get(field); private set => Set(ref field, value); } = [];
    public List<PlexHub> Hubs { get => Get(field); private set => Set(ref field, value); } = [];
    /// <summary>What you've played most, for the Top 10 look.</summary>
    public List<PlexItem> TopTen { get => Get(field); private set => Set(ref field, value); } = [];
    public bool IsLoading { get => Get(field); private set => Set(ref field, value); } = true;
    private int load, loadTop;

    public async Task Load(AppModel app)
    {
        var mine = ++load;
        var answers = await app.ConnectedServers.Gather(s => s.HomeHubs());
        // Nobody answered, such as just after waking up: what's here is better than an empty page.
        if (mine != load || (answers.Count == 0 && !IsLoading)) return;
        var all = answers.SelectMany(h => h).ToList();
        ContinueWatching = [.. all.Where(h => h.IsContinueWatching).SelectMany(h => h.Items).DistinctBy(i => i.Id).OrderByDescending(i => i.LastViewedAt ?? 0)];
        Hubs = [.. all.Where(h => !h.IsContinueWatching && h.Items.Count > 0)];
        IsLoading = false;
    }

    public async Task LoadTopTen(AppModel app)
    {
        var mine = ++loadTop;
        var libraries = app.Servers.SelectMany(s => s.Libraries.Select(l => (s.Connection, l.Key))).Where(l => l.Connection != null);
        var found = await libraries.Gather(l => l.Connection!.MostPlayed(l.Key));
        if (mine == loadTop) TopTen = [.. found.SelectMany(i => i).OrderByDescending(i => i.ViewCount ?? 0).Take(10)];
    }
}

public static class HomeScreen
{
    public static UIElement Build(Ui ui, Entry entry)
    {
        var app = ui.App;
        var data = entry.Kept(() => new HomeData());
        var look = Look.Current;
        When(() => (_, _) = (app.RefreshID, app.ConnectedServers), () =>
        {
            data.Load(app).Go();
            if (look == Look.TopTen) data.LoadTopTen(app).Go();
        });

        // The Sidebar look starts with what you were watching; the others with a big picture.
        PlexItem? Feature() => look == Look.Sidebar ? null : data.ContinueWatching.FirstOrDefault() ?? data.Hubs.SelectMany(h => h.Items).FirstOrDefault(i => i.Art != null);
        UIElement? Continue() => data.ContinueWatching.Count == 0 ? null
            : Shelf("Continue Watching", data.ContinueWatching, ItemCards.WideHeight, ui.Padding, (item, _) => ItemCards.Wide(ui, item, () => app.Play(item).Go(), menu: () => ui.Open(item)));
        FrameworkElement Inset(UIElement? child, double top) => new Border { Child = child, Visibility = Shown(child != null) }.Bind(b => b.Padding = new(ui.Padding, top, ui.Padding, 0));

        var ready = Live(() =>
        {
            if (data.IsLoading) return null;
            var page = new StackPanel { Padding = new(0, 0, 0, 48) };
            void Add(Func<UIElement?> part) => page.Children.Add(Live(part));
            if (look == Look.Sidebar) Add(() => Inset(SearchBox(ui), 20));
            else Add(() => Feature() is not { } item ? null : look == Look.TopTen ? Banner(ui, item) : Inset(SplitBanner(ui, item), 14));
            Add(() => app.OfflineServers.Count > 0 && app.ConnectedServers.Count > 0 ? Inset(OfflineNotice(app), 20) : null);
            Add(() => SleepJournal.Shared.BannerRecord is { } record ? Inset(ItemCards.Doze(ui, record), 20) : null);
            if (look == Look.Sidebar) Add(Continue);
            Add(() => GoToSleep.Plan(data.ContinueWatching, SleepMix.Shared.Shows.Count, Prefs.Int(Prefs.GoToSleepMinutes), Prefs.Bool(Prefs.GoToSleepDims)) is { } plan ? Inset(GoToSleepCard(ui, plan), 24) : null);
            if (look == Look.TopTen) Add(() => data.TopTen.Count < 3 ? null : TopTen(ui, data.TopTen));
            if (look != Look.Sidebar) Add(Continue);
            // Ember shows what's new as a wall of posters instead of rows.
            if (look == Look.Ember) Add(() => data.Hubs.Where(h => h.IsRecent).SelectMany(h => h.Items).DistinctBy(i => i.Id).ToList() is { Count: > 0 } wall ? Inset(PosterWall(ui, wall), 26) : null);
            Add(() =>
            {
                var rows = new StackPanel();
                foreach (var hub in data.Hubs.Where(h => look != Look.Ember || !h.IsRecent))
                {
                    var wide = hub.Items.Any(i => i.Type is "episode" or "clip");
                    var tall = hub.Items.Any(i => i.Type is not ("episode" or "clip"));
                    rows.Children.Add(Shelf(app.HasSeveralServers ? $"{hub.Title}  ·  {hub.ServerName}" : hub.Title, hub.Items, tall ? ItemCards.PosterHeight : ItemCards.WideHeight, ui.Padding, (item, _) =>
                        item.Type is "episode" or "clip" ? ItemCards.Wide(ui, item, () => ui.Open(item)) : ItemCards.Poster(ui, item).With(b => b.Width = ItemCards.PosterWidth)));
                }
                return rows;
            });
            Add(() => data.ContinueWatching.Count == 0 && data.Hubs.Count == 0 ? Status("Nothing here yet. Add some movies or shows to your Plex server.", Icons.Movie) : null);
            return Scroll(page);
        });
        return Layers(ready, Live(() => data.IsLoading ? Status("Loading your shows…", loading: true) : null));
    }

    /// <summary>Looks like a search field; opens Search.</summary>
    private static Button SearchBox(Ui ui) => Press(Row(12, Icon(Icons.Search, 16, Theme.Subtle), Label("Search your library", 14.5, Theme.Subtle)), "Search your library", () => ui.GoTo(Page.Search), 10,
        Look.Current.Surface.Brush(), Look.Current.Accent.Fade(0.14).Brush()).With(b => (b.Padding, b.HorizontalAlignment) = (new(16, 11, 16, 12), HorizontalAlignment.Stretch));

    /// <summary>Posters with their place beside them, partly behind.</summary>
    private static FrameworkElement TopTen(Ui ui, List<PlexItem> items) => Shelf($"Your Top {items.Count}", items, 134 * 1.5 + ItemCards.TitlesHeight, ui.Padding, (item, i) =>
    {
        var number = new Grid { VerticalAlignment = VerticalAlignment.Top, HorizontalAlignment = HorizontalAlignment.Left, Margin = new(0, 40, 0, 0) }.Named($"Number {i + 1}");
        TextBlock Digits(double x, double y, Windows.UI.Color color) => new()
        {
            Text = $"{i + 1}", FontFamily = Theme.Bebas, FontSize = 220, LineHeight = 220, LineStackingStrategy = LineStackingStrategy.BlockLineHeight, CharacterSpacing = i >= 9 ? -45 : 0,
            Foreground = color.Brush(), TextWrapping = TextWrapping.NoWrap, RenderTransform = new Microsoft.UI.Xaml.Media.TranslateTransform { X = x, Y = y },
        };
        // An outline: the number in grey a little to every side, with one in the page's colour on top.
        for (var a = 0; a < 16; a++) number.Children.Add(Digits(2.6 * Math.Cos(a * Math.PI / 8), 2.6 * Math.Sin(a * Math.PI / 8), Theme.Rgb(0x8D8F99)));
        number.Children.Add(Digits(0, 0, Look.Current.Background));
        return Layers(number, ItemCards.Poster(ui, item).With(b => (b.Width, b.HorizontalAlignment) = (134, HorizontalAlignment.Right))).With(g => g.Width = i >= 9 ? 262 : 206);
    });

    private static StackPanel PosterWall(Ui ui, List<PlexItem> items)
    {
        var columns = Math.Max(3, (int)((ui.Width - 2 * ui.Padding + 16) / (168 + 16)));
        var wall = new Grid { ColumnSpacing = 16, RowSpacing = 18 };
        for (var c = 0; c < columns; c++) wall.ColumnDefinitions.Add(new() { Width = new(1, GridUnitType.Star) });
        foreach (var (i, item) in items.Take(columns * 4).Index())
        {
            if (i % columns == 0) wall.RowDefinitions.Add(new() { Height = GridLength.Auto });
            var card = ItemCards.Poster(ui, item);
            card.HorizontalAlignment = HorizontalAlignment.Stretch;
            Grid.SetColumn(card, i % columns);
            Grid.SetRow(card, i / columns);
            wall.Children.Add(card);
        }
        return Column(12, ShelfTitle("Recently Added"), wall);
    }

    /// <summary>A large backdrop for what you were last watching, with Play and More Info.</summary>
    private static Grid Banner(Ui ui, PlexItem item)
    {
        var back = Look.Current.Background;
        return Layers(
            Picture(ui.App.ServerFor(item)?.ImageURL(item.BackdropPath ?? item.LandscapePath, 1920, 1080)),
            new Border { Background = Theme.Gradient(false, (0, back.Fade(0.35)), (0.35, back.Fade(0)), (0.85, back.Fade(0.93)), (1, back)) },
            new Border { Background = Theme.Gradient(true, (0, back.Fade(0.8)), (0.6, back.Fade(0))) },
            Details(ui, item, ui.IsNarrow).With(d => d.VerticalAlignment = VerticalAlignment.Bottom).Margin(ui.Padding, 20, ui.Padding, 20)).Bind(g => g.Height = Math.Clamp(ui.Height * 0.62, 330, 620));
    }

    /// <summary>Ember's first card: words on one side, the picture on the other.</summary>
    private static Border SplitBanner(Ui ui, PlexItem item)
    {
        var url = ui.App.ServerFor(item)?.ImageURL(item.BackdropPath ?? item.LandscapePath, 1280, 720);
        var details = Details(ui, item, ui.Width < 1100);
        return new Border
        {
            Background = Look.Current.Surface.Brush(), CornerRadius = new(26),
            Child = ui.IsNarrow
                ? Rows((Picture(url).With(p => p.Height = 190), 0), (details.Margin(20, 18, 20, 20), 0))
                : Columns(0, (details.With(d => d.VerticalAlignment = VerticalAlignment.Center).Margin(32, 28, 32, 28), 2), (Picture(url).With(p => p.MinHeight = 290), 3)).With(g => g.Height = 300),
        };
    }

    /// <summary>The featured title, where you are in it, and its buttons.</summary>
    private static StackPanel Details(Ui ui, PlexItem item, bool small)
    {
        var title = Label(item.CardTitle, small ? 30 : 42, weight: Theme.Heavy, lines: 2).Heading();
        title.TextWrapping = TextWrapping.Wrap;
        if (Look.Current == Look.TopTen) (title.FontFamily, title.FontSize, title.FontWeight) = (Theme.Bebas, small ? 56 : 84, Microsoft.UI.Text.FontWeights.Normal);
        return Column(0,
            title,
            item.IsEpisode ? Label(item.CardSubtitle, 16, Theme.Argb(0xCCFFFFFF), lines: 1).Margin(0, 6, 0, 0) : null,
            item.Progress is { } progress ? new Border { Child = ProgressLine(progress), CornerRadius = new(2), Width = 220, HorizontalAlignment = HorizontalAlignment.Left }.Margin(0, 12, 0, 0) : null,
            item.RemainingText is { } left ? Label(left, 13, Theme.Argb(0xCCFFFFFF)).Margin(0, 5, 0, 0) : null,
            Wrap(12,
                Primary(item.Progress != null ? "Resume" : "Play", Icons.Play, () => ui.App.Play(item).Go()),
                Secondary("More Info", Icons.Info, () => ui.Open(item))).Margin(0, 18, 0, 0));
    }

    public static string OfflineHeadline(IReadOnlyList<string> names)
    {
        var list = names.Count <= 2 ? string.Join(" and ", names) : $"{names.Count} of your servers";
        return names.Count == 1 ? $"{list} is offline, so its shows aren't here." : $"{list} are offline, so their shows aren't here.";
    }

    private static Border OfflineNotice(AppModel app) => new()
    {
        Background = Theme.Offline.Fade(0.1).Brush(), BorderBrush = Theme.Offline.Fade(0.25).Brush(), BorderThickness = new(1), CornerRadius = new(14), Padding = new(16, 11, 12, 12),
        Child = Columns(14,
            (Icon(Icons.Offline, 20, Theme.Offline), 0),
            (Column(2, Label(OfflineHeadline([.. app.OfflineServers.Select(s => s.Name)]), 14, weight: Theme.SemiBold), Label("Check that the server's computer is awake and Plex Media Server is running.", 13, Theme.Subtle)), 1),
            (Secondary("Try Again", Icons.Refresh, () =>
            {
                foreach (var server in app.OfflineServers) app.Reconnect(server.Id).Go();
            }).With(b => b.VerticalAlignment = VerticalAlignment.Center), 0)),
    };

    /// <summary>Start bedtime in one click.</summary>
    private static Border GoToSleepCard(Ui ui, GoToSleep plan)
    {
        var stats = SleepStats.Shared;
        var suggested = stats.SuggestedTimer is { } s && s != plan.Minutes ? s : (int?)null;
        var words = Column(3,
            Label("Ready for bed?", 16, weight: Theme.Bold),
            Label(plan.Summary, 14, Theme.Subtle),
            stats.Sentence is not { } sentence ? null : Label(suggested == null ? sentence : $"{sentence} A {suggested}-minute timer would cover most nights.", 13, Theme.Subtle).Margin(0, 5, 0, 0),
            stats.Sentence == null || suggested is not { } minutes ? null : new HyperlinkButton { Content = $"Use {minutes} minutes", Padding = new(0, 3, 0, 3) }.With(b => b.Click += (_, _) => Prefs.Set(Prefs.GoToSleepMinutes, minutes)));
        var go = Primary("Go to Sleep", Icons.Moon, () => ui.App.Play(plan.Request));
        return Box(ui.IsNarrow ? Column(12, words, go)
            : Columns(16, (Icon(Icons.Moon, 26, Look.Current.Accent), 0), (words.With(w => w.VerticalAlignment = VerticalAlignment.Center), 1), (go.With(b => b.VerticalAlignment = VerticalAlignment.Center), 0)), Theme.Card, 16, 18, 15);
    }
}
