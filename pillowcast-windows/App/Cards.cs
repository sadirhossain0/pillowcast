using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Pillowcast.Kit;

namespace Pillowcast;

/// <summary>What stands for a movie, show or episode in rows and grids.</summary>
public static class ItemCards
{
    public const double TitlesHeight = 46, PosterWidth = 150, WideWidth = 280;
    public const double PosterHeight = PosterWidth * 1.5 + TitlesHeight, WideHeight = WideWidth * 9 / 16 + TitlesHeight;

    private static StackPanel WithTitles(UIElement picture, string title, string subtitle) =>
        Column(0, picture, Label(title, 14, weight: Theme.SemiBold, lines: 1).Margin(2, 8, 2, 0), Label(subtitle, 12, Theme.Subtle, lines: 1).Margin(2, 1, 2, 0));

    private static TextBlock Placeholder(string title) => Label(title, 13, Theme.Faint, lines: 3).Centered().Margin(10, 0, 10, 0).With(t => t.VerticalAlignment = VerticalAlignment.Center);

    private static Button OpenOnRightClick(this Button button, Action? menu)
    {
        if (menu == null) return button;
        button.ContextRequested += (_, e) =>
        {
            e.Handled = true;
            menu();
        };
        return button;
    }

    /// <summary>Tall: movies, shows, seasons, collections, playlists. A right click looks after one on your own server.</summary>
    public static Button Poster(Ui ui, PlexItem item)
    {
        var server = ui.App.ServerFor(item);
        var picture = Picture(server?.ImageURL(item.PosterPath, 300, 450), 11, Placeholder(item.CardTitle));
        if (item.Progress is { } progress) picture.Children.Add(ProgressLine(progress));
        if (item.UnwatchedCount is { } unwatched)
            picture.Children.Add(new Border { Background = Look.Current.Gradient, CornerRadius = new(10), Padding = new(7, 1, 7, 2), Child = Label($"{unwatched}", 11, Theme.Black, Theme.Bold) }.At(HorizontalAlignment.Right, VerticalAlignment.Top).Margin(6, 6, 6, 6));
        else if (!item.IsWatched && item.IsPlayable && item.Progress == null)
            picture.Children.Add(new Border { Background = Look.Current.Gradient, CornerRadius = new(5), Width = 10, Height = 10 }.At(HorizontalAlignment.Right, VerticalAlignment.Top).Margin(7, 7, 7, 7));
        return Press(WithTitles(Shape.Poster(picture), item.CardTitle, item.CardSubtitle), item.CardTitle, () => ui.Open(item), 11, grow: 1.04)
            .OpenOnRightClick(item.CanBeManaged() && server is { Owned: true } ? () => ui.ShowManageItem(item) : null);
    }

    /// <summary>Continue Watching, episodes, extras.</summary>
    public static Button Wide(Ui ui, PlexItem item, Action click, string? subtitle = null, Action? menu = null, double width = WideWidth)
    {
        var picture = Picture(ui.App.ServerFor(item)?.ImageURL(item.LandscapePath, 560, 316), 11, Placeholder(item.CardTitle));
        if (item.Progress is { } progress) picture.Children.Add(ProgressLine(progress));
        if (item is { IsWatched: true, IsEpisode: true })
            picture.Children.Add(Box(Icon(Icons.Check, 11, Look.Current.Accent), Theme.Argb(0xAA000000), 11, 5, 5).At(HorizontalAlignment.Right, VerticalAlignment.Top).Margin(6, 6, 6, 6));
        return Press(WithTitles(Shape.Wide(picture), item.CardTitle, subtitle ?? item.RemainingText ?? item.CardSubtitle), item.CardTitle, click, 11, grow: 1.03).With(b => b.Width = width).OpenOnRightClick(menu);
    }

    public static FrameworkElement PosterShelf(Ui ui, string title, IReadOnlyList<PlexItem> items) =>
        Shelf(title, items, PosterHeight, ui.Padding, (item, _) => Poster(ui, item).With(b => b.Width = PosterWidth));

    /// <summary>"You dozed off here": resume from the last moment you were awake.</summary>
    public static Border Doze(Ui ui, DozeRecord record)
    {
        var app = ui.App;
        var look = Look.Current;
        var slept = record.NeedsAnswer ? $" {char.ToUpperInvariant(record.SleptSummary[0])}{record.SleptSummary[1..]} played while you slept." : "";
        return new Border
        {
            Background = Theme.Gradient(true, (0, look.Deep.Fade(0.35)), (1, look.Glow.Fade(0.12))), BorderBrush = look.Accent.Fade(0.35).Brush(), BorderThickness = new(1), CornerRadius = new(16), Padding = new(16, 14, 12, 16),
            Child = Columns(14,
                (Icon(Icons.Moon, 26, look.Accent).With(i => i.VerticalAlignment = VerticalAlignment.Top).Margin(0, 4, 0, 0), 0),
                (Column(3,
                    Label($"You dozed off {record.WhenText()}", 16, weight: Theme.Bold),
                    Label($"{Text.Join(" · ", record.Item.Title, record.Item.Code)}, at {Text.Time(record.Position)}.{slept}", 14, Theme.Subtle),
                    Wrap(10,
                        Primary("Pick Up There", Icons.Play, () => app.ResumeDoze(record).Go()),
                        record.NeedsAnswer ? Secondary("They Count", Icons.Check, () => SleepJournal.Shared.Update(record.Id, r => r with { Answered = true })) : null).Margin(0, 10, 0, 0)), 1),
                (IconButton("Dismiss", Icons.Close, () => SleepJournal.Shared.Update(record.Id, r => r with { BannerDismissed = true }), 13).With(b => b.VerticalAlignment = VerticalAlignment.Top), 0)),
        };
    }
}
