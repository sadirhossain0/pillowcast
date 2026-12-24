using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Pillowcast.Kit;

namespace Pillowcast;

/// <summary>A movie, show, season, episode, collection or playlist, with what belongs to it.</summary>
public sealed class DetailData(PlexItem item) : Model
{
    public PlexItem Item { get => Get(field); private set => Set(ref field, value); } = item;
    public List<PlexItem> Children { get => Get(field); private set => Set(ref field, value); } = [];
    public List<PlexItem> Related { get => Get(field); private set => Set(ref field, value); } = [];
    public List<PlexItem> Extras { get => Get(field); private set => Set(ref field, value); } = [];
    public bool IsLoading { get => Get(field); private set => Set(ref field, value); } = true;
    public string? Error { get => Get(field); private set => Set(ref field, value); }
    private int version;

    public async Task Load(AppModel app, bool startOver = false)
    {
        var mine = ++version;
        if (startOver) (IsLoading, Error) = (true, null);
        try
        {
            var server = app.ServerFor(Item) ?? throw new PlexException("The server this is on isn't connected.");
            var full = Item.IsCollection || Item.IsPlaylist ? Item : await server.Metadata(Item.RatingKey);
            var children = await (full.Type switch
            {
                "show" or "season" => server.Children(full.RatingKey),
                "collection" => server.Items(full.Key.Length > 0 ? full.Key : $"/library/collections/{full.RatingKey}/children"),
                "playlist" => server.PlaylistItems(full.RatingKey),
                _ => Task.FromResult<List<PlexItem>>([]),
            });
            if (mine != version) return;
            (Children, Item, Error, IsLoading) = (children, full, null, false);
            if (full.Type is not ("movie" or "show")) return;
            var (related, extras) = (server.Related(full.RatingKey).OrNull(), server.Extras(full.RatingKey).OrNull());
            var (r, x) = (await related ?? [], await extras ?? []);
            if (mine == version) (Related, Extras) = (r, x);
        }
        catch (PlexException e)
        {
            if (mine != version) return;
            // What's already showing is better than nothing.
            if (IsLoading) Error = e.Message; else app.Say(e.Message);
            IsLoading = false;
        }
    }
}

public static class DetailScreen
{
    public static UIElement Build(Ui ui, Entry entry, PlexItem first)
    {
        var app = ui.App;
        var data = entry.Kept(() => new DetailData(first));
        When(() => _ = app.RefreshID, () => data.Load(app).Go());

        var back = Look.Current.Background;
        // Only a different picture is loaded again, not every time something else about the item changes.
        var art = new State<string?>(null);
        new Effect(() => art.Value = app.ServerFor(data.Item)?.ImageURL(data.Item.BackdropPath ?? data.Item.PosterPath, 1600, 900));
        var backdrop = Layers(Live(() => Picture(art.Value)), new Border { Background = Theme.Gradient(false, (0, back.Fade(0.55)), (1, back)) });
        backdrop.VerticalAlignment = VerticalAlignment.Top;
        backdrop.Bind(b => b.Height = Math.Min(ui.Width * 9 / 16, 900));

        var ready = Live(() =>
        {
            if (data.IsLoading || data.Error != null) return null;
            var page = new StackPanel { Padding = new(0, 72, 0, 48) };
            void Add(Func<UIElement?> part) => page.Children.Add(Live(part));
            Border Inset(UIElement child, double top) => new() { Child = child, Padding = new(ui.Padding, top, ui.Padding, 0) };
            Add(() => Inset(Header(ui, data), 0));
            Add(() => SleepJournal.Shared.RecordFor(data.Item) is { } record ? Inset(ItemCards.Doze(ui, record), 20) : null);
            Add(() => data.Item.Summary is { Length: > 0 } summary
                ? Inset(Label(summary, 15, Theme.Argb(0xDDFFFFFF)).With(t => (t.MaxWidth, t.LineHeight, t.HorizontalAlignment, t.IsTextSelectionEnabled) = (840, 23, HorizontalAlignment.Left, true)), 24) : null);
            Add(() => data.Children.Count == 0 ? null : data.Item.Type switch
            {
                "show" => ItemCards.PosterShelf(ui, "Seasons", data.Children),
                "collection" => ItemCards.PosterShelf(ui, "In This Collection", data.Children),
                "season" or "playlist" => Inset(Column(8, ShelfTitle(data.Item.IsPlaylist ? "In This Playlist" : "Episodes"), Episodes(ui, data)), 28),
                _ => null,
            });
            Add(() => data.Item.Roles.Count == 0 ? null : Shelf("Cast", data.Item.Roles.Take(24).ToList(), 146, ui.Padding, (role, _) => CastCard(ui, role, data.Item)));
            Add(() => data.Extras.Count == 0 ? null : Shelf("Trailers & Extras", data.Extras, 260 * 9 / 16.0 + ItemCards.TitlesHeight, ui.Padding, (x, _) => ItemCards.Wide(ui, x, () => ui.Open(x), x.ExtraLabel, width: 260)));
            Add(() => data.Related.Count == 0 ? null : ItemCards.PosterShelf(ui, "More Like This", data.Related));
            Add(() => Inset(Facts(data.Item), 28));
            return Scroll(page);
        });
        var state = Live(() => data.Error is { } error ? Status(error, Icons.Offline, action: "Try Again", onAction: () => data.Load(app, startOver: true).Go())
            : data.IsLoading ? Status("Loading…", loading: true) : null);
        return Layers(backdrop, ready, state, IconButton("Back", Icons.Back, () => ui.Back()).At(HorizontalAlignment.Left, VerticalAlignment.Top).Margin(12, 12, 0, 0)
            .With(b => b.Background = Theme.Argb(0x66000000).Brush()));
    }

    private static Panel Header(Ui ui, DetailData data)
    {
        var item = data.Item;
        var server = ui.App.ServerFor(item);
        var (width, ratio) = item.IsEpisode ? (ui.IsNarrow ? 240 : 290, 16 / 9.0) : (ui.IsNarrow ? 150 : 210, 2 / 3.0);
        var picture = Picture(item.IsEpisode ? server?.ImageURL(item.Thumb, 560, 316) : server?.ImageURL(item.PosterPath, 400, 600), 12).Size(width, width / ratio);
        picture.HorizontalAlignment = HorizontalAlignment.Left;
        var text = Words(ui, data);
        return ui.IsNarrow ? Column(20, picture, text) : Columns(32, (picture, 0), (text.With(t => t.VerticalAlignment = VerticalAlignment.Bottom), 1));
    }

    private static StackPanel Words(Ui ui, DetailData data)
    {
        var app = ui.App;
        var item = data.Item;
        var server = app.ServerFor(item);
        var facts = Text.Join("  ·  ",
            item.IsEpisode ? item.GrandparentTitle : null, item.EpisodeCode, $"{item.Year}", item.ContentRating, item.IsPlayable ? item.DurationText : null,
            item is { Type: "show", ChildCount: { } seasons } ? Text.Plural(seasons, "season") : null,
            item.AudienceRating is { } rating ? $"★ {rating:0.0}" : null, app.HasSeveralServers ? app.ServerName(item.ServerID) : null);

        var buttons = Wrap(11);
        void Add(UIElement button) => buttons.Children.Add(button);
        var resumable = item.Progress != null;
        if (!item.IsCollection) Add(Primary(resumable ? "Resume" : item.IsContainer ? "Play Next Episode" : "Play", Icons.Play, () => app.Play(item).Go()));
        if (resumable) Add(Secondary("From the Start", Icons.Restart, () => app.Play(new PlayRequest(item) { Resume = false })));
        if (data.Extras.FirstOrDefault(x => x.IsTrailer) is { } trailer) Add(Secondary("Trailer", Icons.Movie, () => ui.Open(trailer)));
        if (item.IsPlayable || item.IsContainer) Add(Secondary(item.IsWatched ? "Mark Unwatched" : "Mark Watched", item.IsWatched ? Icons.Close : Icons.Check, () => app.SetWatched(item, !item.IsWatched).Go()));
        if (item.Type == "show")
        {
            // Random episodes of this show, one after another, played privately like the Sleep Mix.
            Add(Secondary("Shuffle", Icons.Shuffle, () => app.Play(new PlayRequest(item, isPrivate: true) { Resume = false, ShuffleShow = new MixShow(item) })));
            Add(Secondary(SleepMix.Shared.Contains(item) ? "In Sleep Mix" : "Add to Sleep Mix", Icons.Moon, () => SleepMix.Shared.Toggle(item), SleepMix.Shared.Contains(item) ? Look.Current.Accent.Fade(0.28) : null));
        }
        if (item.IsPlayable || item.IsContainer) Add(Secondary("Play Privately", Icons.Hidden, () => app.Play(item, isPrivate: true).Go()));
        if (item.CanBeManaged() && server is { Owned: true }) Add(Secondary("Manage", Icons.More, () => ui.ShowManageItem(item, () => ui.Back())));

        return Column(0,
            Label(item.Type == "season" ? $"{item.ParentTitle} · {item.Title}" : item.Title, 30, weight: Theme.Heavy).Heading(),
            string.IsNullOrEmpty(item.Tagline) ? null : Label(item.Tagline, 14, Theme.Subtle).With(t => t.FontStyle = Windows.UI.Text.FontStyle.Italic).Margin(0, 3, 0, 0),
            Label(facts, 14, Theme.Subtle).Margin(0, 8, 0, 0),
            item.Genres.Count == 0 ? null : Label(string.Join(", ", item.Genres.Take(4)), 14, Theme.Faint).Margin(0, 3, 0, 0),
            buttons.Margin(0, 18, 0, 0));
    }

    private static FrameworkElement CastCard(Ui ui, PlexRole role, PlexItem item)
    {
        var picture = Picture(ui.App.ServerFor(item)?.ImageURL(role.Thumb, 200, 200), 48, Label(role.Name.Length > 0 ? role.Name[..1] : "", 30, Theme.Faint).Middle()).Size(96, 96);
        picture.HorizontalAlignment = HorizontalAlignment.Center;
        var card = Press(Column(0, picture, Label(role.Name, 13, weight: Theme.SemiBold, lines: 1).Centered().Margin(0, 8, 0, 0), Label(role.Character, 12, Theme.Subtle, lines: 1).Centered()),
            role.Name, () => ui.Push(new Page.PersonPage(role, item.ServerID)), 12, grow: 1.03);
        (card.Width, card.IsEnabled) = (112, role.TagID != null);
        return card;
    }

    private static ItemsRepeater Episodes(Ui ui, DetailData data)
    {
        var playlist = data.Item.IsPlaylist ? data.Item.RatingKey : null;
        return new ItemsRepeater
        {
            Layout = new StackLayout { Spacing = 10 }, ItemTemplate = new Cards<PlexItem>((item, _) => EpisodeRow(ui, item, playlist)),
            ItemsSource = data.Children.Select((item, i) => new Numbered<PlexItem>(item, i)).ToList(),
        };
    }

    /// <summary>An episode of a season, or a playlist's video, with its picture and summary. A right click opens its page.</summary>
    private static FrameworkElement EpisodeRow(Ui ui, PlexItem item, string? playlist)
    {
        var picture = Picture(ui.App.ServerFor(item)?.ImageURL(item.LandscapePath, 440, 248), 8);
        if (item.Progress is { } progress) picture.Children.Add(ProgressLine(progress));
        picture.Children.Add(Box(Icon(Icons.Play, 15), Theme.Argb(0x99000000), 18, 10, 10).Middle());
        var width = ui.IsNarrow ? 140 : 220;
        var row = Columns(16,
            (picture.Size(width, width * 9 / 16.0), 0),
            (Column(3,
                Columns(8,
                    (Label(item.IsEpisode && playlist == null ? $"{item.Index}. {item.Title}" : item.CardTitle, 15, weight: Theme.Bold, lines: 2).With(t => t.TextWrapping = TextWrapping.Wrap), 1),
                    (item.IsWatched ? Icon(Icons.Check, 14, Look.Current.Accent).Named("Watched") : null, 0)),
                Label(Text.Join("  ·  ", playlist != null && item.IsEpisode ? item.CardSubtitle : null, item.RemainingText ?? item.DurationText), 13, Theme.Subtle),
                ui.IsNarrow || string.IsNullOrEmpty(item.Summary) ? null : Label(item.Summary, 13.5, Theme.Argb(0xBBFFFFFF), lines: 3).With(t => t.TextWrapping = TextWrapping.Wrap).Margin(0, 4, 0, 0)).With(c => c.VerticalAlignment = VerticalAlignment.Center), 1),
            (IconButton("Details", Icons.Info, () => ui.Open(item), 15).With(b => b.VerticalAlignment = VerticalAlignment.Center), 0));
        row.Padding = new(10);
        var button = Press(row, item.IsEpisode ? $"{item.EpisodeCode} {item.Title}" : item.CardTitle, () => ui.App.Play(new PlayRequest(item) { PlaylistKey = playlist }), 12, Theme.Card.Brush(), Theme.Hover.Brush());
        button.HorizontalAlignment = HorizontalAlignment.Stretch;
        button.ContextRequested += (_, e) =>
        {
            e.Handled = true;
            ui.Open(item);
        };
        return button;
    }

    private static Flow Facts(PlexItem item)
    {
        var media = item.Media.FirstOrDefault();
        var flow = Wrap(40);
        foreach (var (name, value) in new[]
        {
            ("Directed by", string.Join(", ", item.Directors)), ("Written by", string.Join(", ", item.Writers.Take(4))), ("Studio", item.Studio ?? ""),
            ("Video", media?.VideoResolution is { } size ? $"{size.ToUpperInvariant()} {media.VideoCodec?.ToUpperInvariant()}" : ""),
        }) if (value.Trim().Length > 0) flow.Children.Add(Column(2, Label(name, 12, Theme.Faint), Label(value)));
        return flow;
    }
}
