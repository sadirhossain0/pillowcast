using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Pillowcast.Kit;

namespace Pillowcast;

public abstract record Page(string Key, string Title)
{
    public sealed record HomePage() : Page("home", "Home");
    public sealed record SearchPage() : Page("search", "Search");
    public sealed record MixPage() : Page("mix", "Sleep Mix");
    public sealed record PlaylistsPage() : Page("playlists", "Playlists");
    public sealed record SettingsPage() : Page("settings", "Settings");
    public sealed record LibraryPage(PlexLibrary Library) : Page($"library/{Library.Id}", Library.Title);
    public sealed record DetailPage(PlexItem Item) : Page($"detail/{Item.Id}", Item.Title);
    public sealed record PersonPage(PlexRole Role, string ServerID) : Page($"person/{ServerID}/{Role.TagID}", Role.Name);
    public sealed record ServerPage(PlexServer Server) : Page($"server/{Server.MachineID}", Server.Name);

    public static readonly Page Home = new HomePage(), Search = new SearchPage(), Mix = new MixPage(), Playlists = new PlaylistsPage(), Settings = new SettingsPage();
}

/// <summary>A page that's open, with what it has loaded, so a change of look doesn't start it over.</summary>
public sealed class Entry(Page page)
{
    public Page Page => page;
    private object? data;
    public T Kept<T>(Func<T> make) where T : class => (T)(data ??= make());
}

/// <summary>Where you are in the app, and what's asked of you.</summary>
public sealed class Ui(AppModel app, Updater updater, MainWindow window) : Model
{
    public AppModel App => app;
    public Updater Updater => updater;

    /// <summary>The first is one of the main pages; the rest were opened from it.</summary>
    public List<Entry> Stack { get => Get(field); private set => Set(ref field, value); } = [new(Page.Home)];
    public Page Main => Stack[0].Page;

    public bool IsNarrow { get => Get(field); private set => Set(ref field, value); }
    /// <summary>In steps, so that not everything changes with every pixel.</summary>
    public double Height { get => Get(field); private set => Set(ref field, value); } = 760;
    public double Width { get => Get(field); private set => Set(ref field, value); } = 1200;
    public double Padding => IsNarrow ? 18 : 32;

    public void Resized(double width, double height)
    {
        IsNarrow = width < 760;
        Width = Math.Round(width / 40) * 40;
        Height = Math.Round(height / 20) * 20;
    }

    public void GoTo(Page page)
    {
        if (Stack.Count > 1 || Main.Key != page.Key) Stack = [new(page)];
    }

    public void Push(Page page) => Stack = [.. Stack, new(page)];

    public bool Back()
    {
        if (Stack.Count > 1) Stack = Stack[..^1];
        else if (Main != Page.Home) GoTo(Page.Home);
        else return false;
        return true;
    }

    /// <summary>Opens a movie, show, season, collection or playlist page; plays an extra straight away.</summary>
    public void Open(PlexItem item)
    {
        if (item.Type == "clip") app.Play(new PlayRequest(item) { Resume = false }); else Push(new Page.DetailPage(item));
    }

    // Dialogs, one at a time

    private ContentDialog? dialog;
    private Task closing = Task.CompletedTask;
    public bool IsDialogOpen => dialog != null;
    public void CloseDialog() => dialog?.Hide();

    /// <param name="action">What the main button says, if there is one.</param>
    /// <param name="run">What it does. When it answers false, the dialog stays open.</param>
    public async Task Show(string title, Func<UIElement> content, string? action = null, Func<Task<bool>>? run = null, string close = "Cancel", bool danger = false, bool closeFirst = false)
    {
        // What opened this one closes first.
        CloseDialog();
        await closing;
        if (window.Root.XamlRoot == null) return;
        var done = new TaskCompletionSource();
        closing = done.Task;
        var box = new ContentDialog
        {
            XamlRoot = window.Root.XamlRoot, Title = Label(title, 20, weight: Theme.Bold), CloseButtonText = close, PrimaryButtonText = action ?? "",
            DefaultButton = closeFirst || action == null ? ContentDialogButton.Close : ContentDialogButton.Primary, RequestedTheme = ElementTheme.Dark, CornerRadius = new(14),
        };
        box.Resources["ContentDialogMaxWidth"] = 620.0;
        var life = Effect.Root(() => box.Content = Scroll(content()).With(s => s.Padding = new(0, 0, 14, 0)));
        if (danger) box.PrimaryButtonStyle = new Style(typeof(Button)) { Setters = { new Setter(Control.BackgroundProperty, Theme.Offline.Brush()), new Setter(Control.CornerRadiusProperty, new CornerRadius(4)) } };
        box.PrimaryButtonClick += async (_, e) =>
        {
            if (run == null) return;
            var wait = e.GetDeferral();
            box.IsPrimaryButtonEnabled = false;
            e.Cancel = !await run();
            box.IsPrimaryButtonEnabled = true;
            wait.Complete();
        };
        dialog = box;
        try { await box.ShowAsync(); }
        finally
        {
            dialog = null;
            life.Dispose();
            done.SetResult();
        }
    }
}
