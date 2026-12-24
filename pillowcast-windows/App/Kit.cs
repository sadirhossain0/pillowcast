using System.Numerics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;
using Windows.UI;
using Windows.UI.Text;

namespace Pillowcast;

/// <summary>Short ways to make what the screens are built from. Anything that reads a <see cref="Model"/> keeps up with it.</summary>
public static class Kit
{
    // Keeping up

    /// <summary>Built again whenever something it reads changes. Takes no room when there's nothing to show.</summary>
    public static Grid Live(Func<UIElement?> build)
    {
        var host = new Grid();
        new Effect(() =>
        {
            var child = build();
            host.Children.Clear();
            if (child != null) host.Children.Add(child);
            host.Visibility = Shown(child != null);
        });
        return host;
    }

    /// <summary>Changes the element whenever something <paramref name="set"/> reads changes.</summary>
    public static T Bind<T>(this T element, Action<T> set)
    {
        new Effect(() => set(element));
        return element;
    }

    /// <summary>Does something now, and again when what <paramref name="watch"/> reads has changed.</summary>
    public static void When(Action watch, Action act) => new Effect(() =>
    {
        watch();
        Effect.Untracked(act);
    });

    public static T With<T>(this T element, Action<T> set)
    {
        set(element);
        return element;
    }

    public static Visibility Shown(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    // Placing

    public static T At<T>(this T e, HorizontalAlignment x, VerticalAlignment y) where T : FrameworkElement
    {
        (e.HorizontalAlignment, e.VerticalAlignment) = (x, y);
        return e;
    }

    public static T Middle<T>(this T e) where T : FrameworkElement => e.At(HorizontalAlignment.Center, VerticalAlignment.Center);
    public static T Margin<T>(this T e, double left, double top, double right, double bottom) where T : FrameworkElement
    {
        e.Margin = new(left, top, right, bottom);
        return e;
    }

    public static T Size<T>(this T e, double width, double height) where T : FrameworkElement
    {
        (e.Width, e.Height) = (width, height);
        return e;
    }

    public static T Named<T>(this T e, string name) where T : DependencyObject
    {
        AutomationProperties.SetName(e, name);
        return e;
    }

    public static StackPanel Column(double spacing, params ReadOnlySpan<UIElement?> children) => Stack(Orientation.Vertical, spacing, children);
    public static StackPanel Row(double spacing, params ReadOnlySpan<UIElement?> children)
    {
        foreach (var child in children) if (child is FrameworkElement { VerticalAlignment: VerticalAlignment.Stretch } e) e.VerticalAlignment = VerticalAlignment.Center;
        return Stack(Orientation.Horizontal, spacing, children);
    }

    private static StackPanel Stack(Orientation orientation, double spacing, ReadOnlySpan<UIElement?> children)
    {
        var panel = new StackPanel { Orientation = orientation, Spacing = spacing };
        foreach (var child in children) if (child != null) panel.Children.Add(child);
        return panel;
    }

    /// <summary>On top of each other.</summary>
    public static Grid Layers(params ReadOnlySpan<UIElement?> children)
    {
        var grid = new Grid();
        foreach (var child in children) if (child != null) grid.Children.Add(child);
        return grid;
    }

    /// <summary>Side by side; the ones with a share divide what's left.</summary>
    public static Grid Columns(double spacing, params ReadOnlySpan<(UIElement? Child, double Share)> children)
    {
        var grid = new Grid { ColumnSpacing = spacing };
        foreach (var (child, share) in children)
        {
            if (child == null) continue;
            grid.ColumnDefinitions.Add(new() { Width = share > 0 ? new(share, GridUnitType.Star) : GridLength.Auto });
            Grid.SetColumn((FrameworkElement)child, grid.ColumnDefinitions.Count - 1);
            grid.Children.Add(child);
        }
        return grid;
    }

    /// <summary>One under the other, the same way.</summary>
    public static Grid Rows(params ReadOnlySpan<(UIElement Child, double Share)> children)
    {
        var grid = new Grid();
        foreach (var (child, share) in children)
        {
            grid.RowDefinitions.Add(new() { Height = share > 0 ? new(share, GridUnitType.Star) : GridLength.Auto });
            Grid.SetRow((FrameworkElement)child, grid.RowDefinitions.Count - 1);
            grid.Children.Add(child);
        }
        return grid;
    }

    /// <summary>Side by side, going on below when it's full.</summary>
    public static Flow Wrap(double spacing, params ReadOnlySpan<UIElement?> children)
    {
        var flow = new Flow { Spacing = spacing };
        foreach (var child in children) if (child != null) flow.Children.Add(child);
        return flow;
    }

    public static Border Box(UIElement? child, Color background, double radius = 0, double x = 0, double y = 0) => new()
    {
        Child = child, Background = background.Brush(), CornerRadius = new(radius), Padding = new(x, y, x, y),
    };

    // Words and symbols

    public static TextBlock Label(string? text, double size = 14, Color? color = null, FontWeight? weight = null, int lines = 0) => new()
    {
        Text = text ?? "", FontSize = size, Foreground = (color ?? Theme.White).Brush(), FontWeight = weight ?? Microsoft.UI.Text.FontWeights.Normal,
        TextWrapping = lines == 1 ? TextWrapping.NoWrap : TextWrapping.Wrap, MaxLines = lines, TextTrimming = lines > 0 ? TextTrimming.CharacterEllipsis : TextTrimming.None,
    };

    public static TextBlock Centered(this TextBlock text)
    {
        text.TextAlignment = TextAlignment.Center;
        text.HorizontalAlignment = HorizontalAlignment.Center;
        return text;
    }

    public static TextBlock Heading(this TextBlock text)
    {
        AutomationProperties.SetHeadingLevel(text, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level2);
        return text;
    }

    public static TextBlock Title(string text) => Label(text, 26, weight: Theme.Heavy).Heading();
    public static TextBlock ShelfTitle(string text) => Label(text, 20, weight: Theme.Bold, lines: 1).Heading();

    public static FontIcon Icon(string glyph, double size = 18, Color? color = null) =>
        new() { Glyph = glyph, FontSize = size, FontFamily = Theme.Symbols, Foreground = (color ?? Theme.White).Brush(), IsHitTestVisible = false };

    public static ProgressRing Ring(double size) => new() { Width = size, Height = size, MinWidth = 0, MinHeight = 0, IsActive = true, Foreground = Look.Current.Accent.Brush() };

    // Pictures

    /// <summary>The moon-and-pillow mark.</summary>
    public static Border Logo(double size) => new()
    {
        Width = size, Height = size, CornerRadius = new(size * 0.24),
        Background = new ImageBrush { ImageSource = new BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "logo.png"))), Stretch = Stretch.UniformToFill },
    };

    /// <summary>Artwork from a Plex server, faded in once loaded, over a placeholder.</summary>
    public static Grid Picture(string? url, double radius = 0, UIElement? placeholder = null)
    {
        var grid = new Grid { Background = Look.Current.Surface.Brush(), CornerRadius = new(radius) };
        if (placeholder != null) grid.Children.Add(placeholder);
        if (string.IsNullOrEmpty(url) || !Uri.TryCreate(url, UriKind.Absolute, out var uri)) return grid;
        var image = new Image { Stretch = Stretch.UniformToFill, Opacity = 0, OpacityTransition = new() { Duration = TimeSpan.FromMilliseconds(220) } }.Middle();
        image.ImageOpened += (_, _) => image.Opacity = 1;
        var source = new BitmapImage();
        image.Source = source;
        source.UriSource = uri;
        grid.Children.Add(image);
        return grid;
    }

    /// <summary>A thin line along the bottom of a card.</summary>
    public static Grid ProgressLine(double value, double height = 4) => Columns(0,
        (new Border { Background = Look.Current.Gradient }, Math.Max(0.001, value)),
        (null as UIElement ?? new Border { Background = Theme.Argb(0x66000000).Brush() }, Math.Max(0.001, 1 - value)))
        .With(g => (g.Height, g.VerticalAlignment, g.IsHitTestVisible) = (height, VerticalAlignment.Bottom, false));

    // Buttons

    private static ControlTemplate? plain;
    /// <summary>A button that's only its content: the background and shape are its own.</summary>
    private static ControlTemplate Plain => plain ??= (ControlTemplate)XamlReader.Load("""
        <ControlTemplate TargetType="Button" xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
          <Border Background="{TemplateBinding Background}" CornerRadius="{TemplateBinding CornerRadius}" Padding="{TemplateBinding Padding}">
            <ContentPresenter Content="{TemplateBinding Content}" HorizontalContentAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalContentAlignment="{TemplateBinding VerticalContentAlignment}"/>
          </Border>
        </ControlTemplate>
        """);

    public static Button Press(UIElement content, string name, Action click, double radius = 8, Brush? background = null, Brush? hover = null, double grow = 1)
    {
        var rest = background ?? Theme.Clear.Brush();
        var button = new Button
        {
            Content = content, Template = Plain, Background = rest, CornerRadius = new(radius), Padding = new(0), MinWidth = 0, MinHeight = 0,
            HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch, UseSystemFocusVisuals = true,
            FocusVisualPrimaryBrush = Theme.White.Brush(), FocusVisualMargin = new(-3), ScaleTransition = new() { Duration = TimeSpan.FromMilliseconds(130) },
        }.Named(name);
        button.Click += (_, _) => click();
        void Update()
        {
            button.CenterPoint = new((float)button.ActualWidth / 2, (float)button.ActualHeight / 2, 0);
            button.Scale = new Vector3(button.IsPressed ? 0.97f : button.IsPointerOver && button.IsEnabled ? (float)grow : 1f);
            button.Background = hover != null && button.IsPointerOver ? hover : rest;
        }
        button.RegisterPropertyChangedCallback(ButtonBase.IsPointerOverProperty, (_, _) => Update());
        button.RegisterPropertyChangedCallback(ButtonBase.IsPressedProperty, (_, _) => Update());
        button.IsEnabledChanged += (_, _) => button.Opacity = button.IsEnabled ? 1 : 0.5;
        return button;
    }

    private static StackPanel IconAndText(string? icon, string text, Color color, FontWeight weight) =>
        Row(9, icon == null ? null : Icon(icon, 17, color), Label(text, 15, color, weight, 1));

    /// <summary>The main action on a page.</summary>
    public static Button Primary(string text, string icon, Action click) =>
        Press(IconAndText(icon, text, Theme.Black, Theme.Bold), text, click, 22, Look.Current.Gradient, Look.Current.Glow.Brush(), 1.03).With(b => (b.Padding, b.HorizontalAlignment) = (new(22, 11, 24, 12), HorizontalAlignment.Left));

    /// <summary>A quieter one beside it.</summary>
    public static Button Secondary(string text, string? icon, Action click, Color? background = null) =>
        Press(IconAndText(icon, text, Theme.White, Theme.SemiBold), text, click, 22, (background ?? Theme.Hover).Brush(), Theme.Argb(0x3DFFFFFF).Brush(), 1.03).With(b => (b.Padding, b.HorizontalAlignment) = (new(18, 11, 20, 12), HorizontalAlignment.Left));

    /// <summary>Only a symbol. Its name shows when the mouse rests on it.</summary>
    public static Button IconButton(string name, string icon, Action click, double size = 18, Color? color = null)
    {
        var button = Press(Icon(icon, size, color).Middle(), name, click, (size + 24) / 2, hover: Theme.Hover.Brush()).Size(size + 24, size + 24);
        ToolTipService.SetToolTip(button, name);
        return button;
    }

    /// <summary>A choice shown as a pill.</summary>
    public static Button Chip(string text, bool chosen, Action click, string? icon = null)
    {
        var accent = Look.Current.Accent;
        var button = Press(Row(7, icon == null ? null : Icon(icon, 13), Label(text, 13.5, chosen ? Theme.White : Theme.Argb(0xCCFFFFFF), chosen ? Theme.SemiBold : null, 1)), text, click, 17,
            (chosen ? accent.Fade(0.28) : Theme.Card).Brush(), (chosen ? accent.Fade(0.38) : Theme.Hover).Brush());
        button.Padding = new(14, 7, 14, 8);
        AutomationProperties.SetItemStatus(button, chosen ? "Chosen" : "");
        return button;
    }

    // Rows for Settings, menus and the player's panels

    public static FrameworkElement ListRow(string title, string? subtitle = null, string? icon = null, UIElement? trailing = null, Action? click = null, Color? color = null)
    {
        var row = Columns(14,
            (icon == null ? null : Icon(icon, 18, color ?? Theme.Subtle), 0),
            (Column(2, Label(title, 15, color), string.IsNullOrEmpty(subtitle) ? null : Label(subtitle, 13, Theme.Subtle)).With(c => c.VerticalAlignment = VerticalAlignment.Center), 1),
            (trailing, 0));
        (row.MinHeight, row.Padding) = (52, new(16, 9, 16, 10));
        if (click == null) return row;
        return Press(row, title, click, 10, hover: Theme.Card.Brush()).With(b => (b.HorizontalAlignment, b.FocusVisualMargin) = (HorizontalAlignment.Stretch, new(0)));
    }

    public static FrameworkElement ToggleRow(string title, Func<bool> value, Action<bool> change, string? subtitle = null, string? icon = null, Func<bool>? enabled = null)
    {
        var toggle = new ToggleSwitch { OnContent = "", OffContent = "", MinWidth = 0, Margin = new(0, 0, -6, 0), VerticalAlignment = VerticalAlignment.Center }.Named(title);
        toggle.Bind(t => t.IsOn = value());
        if (enabled != null) toggle.Bind(t => t.IsEnabled = enabled());
        toggle.Toggled += (_, _) =>
        {
            if (toggle.IsOn != value()) change(toggle.IsOn);
        };
        return ListRow(title, subtitle, icon, toggle);
    }

    public static FrameworkElement PrefToggle(string title, string key, string? subtitle = null, string? icon = null) => ToggleRow(title, () => Prefs.Bool(key), on => Prefs.Set(key, on), subtitle, icon);

    public static FrameworkElement ChoiceRow<T>(string title, Func<T> value, IReadOnlyList<(T Value, string Title)> options, Action<T> change, string? subtitle = null)
    {
        var box = new ComboBox { MinWidth = 150, MaxWidth = 300, VerticalAlignment = VerticalAlignment.Center }.Named(title);
        foreach (var option in options) box.Items.Add(option.Title);
        int Chosen() => options.Select(o => o.Value).ToList().IndexOf(value());
        box.Bind(b =>
        {
            b.SelectedIndex = Chosen();
            // A value that isn't one of the choices, such as one set in another app.
            b.PlaceholderText = b.SelectedIndex < 0 ? $"{value()}" : "";
        });
        box.SelectionChanged += (_, _) =>
        {
            if (box.SelectedIndex >= 0 && box.SelectedIndex != Chosen()) change(options[box.SelectedIndex].Value);
        };
        return ListRow(title, subtitle, trailing: box);
    }

    public static TextBlock SectionTitle(string text) => Label(text.ToUpperInvariant(), 12, Look.Current.Accent, Theme.Bold).With(t => t.CharacterSpacing = 90).Heading();

    public static StackPanel Section(string title, params ReadOnlySpan<UIElement?> rows) => Column(7, SectionTitle(title), Box(Column(0, rows), Theme.Card, 12)).Margin(0, 24, 0, 0);

    /// <summary>Loading, empty and error states, the same everywhere.</summary>
    public static StackPanel Status(string text, string? icon = null, bool loading = false, string? action = null, Action? onAction = null) => Column(16,
        loading ? Ring(30) : icon != null ? Icon(icon, 40, Theme.Faint) : null,
        Label(text, 15, Theme.Subtle).Centered(),
        action == null ? null : Secondary(action, Icons.Refresh, onAction!).With(b => b.HorizontalAlignment = HorizontalAlignment.Center)).Middle().Margin(32, 50, 32, 50);

    // Scrolling

    public static ScrollViewer Scroll(UIElement content) => new()
    {
        Content = content, HorizontalScrollMode = ScrollMode.Disabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
    };

    /// <summary>
    /// A titled row of cards that scrolls sideways. Only the ones in view exist. The mouse wheel still scrolls the page,
    /// so there are arrows for the mouse; Shift and the wheel, a touchpad or a finger work too.
    /// </summary>
    public static FrameworkElement Shelf<T>(string title, IReadOnlyList<T> items, double height, double padding, Func<T, int, FrameworkElement> card)
    {
        var repeater = new ItemsRepeater
        {
            Layout = new StackLayout { Orientation = Orientation.Horizontal, Spacing = 16 }, ItemTemplate = new Cards<T>(card),
            ItemsSource = items.Select((item, i) => new Numbered<T>(item, i)).ToList(), Height = height, HorizontalAlignment = HorizontalAlignment.Left,
        };
        // Room around the cards, so that one isn't cut off as it grows.
        var content = new Border { Child = repeater, Padding = new(padding, 8, padding, 8), Background = Theme.Clear.Brush() };
        var scroll = new ScrollViewer
        {
            Content = content, HorizontalScrollMode = ScrollMode.Enabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollMode = ScrollMode.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        content.PointerWheelChanged += (_, e) =>
        {
            var wheel = e.GetCurrentPoint(content).Properties;
            if (wheel.IsHorizontalMouseWheel || e.KeyModifiers.HasFlag(Windows.System.VirtualKeyModifiers.Shift) || ParentScroll(scroll) is not { } page) return;
            e.Handled = true;
            Wheel(page, wheel.MouseWheelDelta);
        };
        Button Arrow(string name, string icon, int way) => Press(Icon(icon, 15).Middle(), name, () => scroll.ChangeView(scroll.HorizontalOffset + way * scroll.ViewportWidth * 0.85, null, null), 20,
            Theme.Argb(0xD0101214).Brush(), Theme.Argb(0xFF30363C).Brush()).Size(40, 40).With(b =>
        {
            b.At(way < 0 ? HorizontalAlignment.Left : HorizontalAlignment.Right, VerticalAlignment.Center).Margin(10, 0, 10, 40);
            (b.IsTabStop, b.Visibility) = (false, Visibility.Collapsed);
        });
        var (left, right) = (Arrow($"Earlier in {title}", Icons.Left, -1), Arrow($"More in {title}", Icons.Right, 1));
        var row = Layers(scroll, left, right);
        var over = false;
        void Update()
        {
            left.Visibility = Shown(over && scroll.HorizontalOffset > 4);
            right.Visibility = Shown(over && scroll.HorizontalOffset < scroll.ScrollableWidth - 4);
        }
        scroll.ViewChanged += (_, _) => Update();
        row.PointerEntered += (_, e) =>
        {
            over = e.Pointer.PointerDeviceType == Microsoft.UI.Input.PointerDeviceType.Mouse;
            Update();
        };
        row.PointerExited += (_, _) =>
        {
            over = false;
            Update();
        };
        return Column(2, ShelfTitle(title).Margin(padding, 0, padding, 0), row).Margin(0, 26, 0, 0);
    }

    private static ScrollViewer? ParentScroll(DependencyObject from)
    {
        for (var e = VisualTreeHelper.GetParent(from); e != null; e = VisualTreeHelper.GetParent(e)) if (e is ScrollViewer s) return s;
        return null;
    }

    private static (WeakReference<ScrollViewer> Page, double To, long At)? wheeling;
    private static void Wheel(ScrollViewer page, int delta)
    {
        // Several notches in a row go on from where the one before is taking it.
        var from = wheeling is { } w && w.Page.TryGetTarget(out var same) && same == page && Time.Ticks - w.At < 250 ? w.To : page.VerticalOffset;
        var to = Math.Clamp(from - delta, 0, page.ScrollableHeight);
        wheeling = (new(page), to, Time.Ticks);
        page.ChangeView(null, to, null);
    }
}

public sealed record Numbered<T>(T Item, int Index);

/// <summary>Makes the cards of a list as they come into view. Each has its own effects, which end when it's out of view.</summary>
public sealed partial class Cards<T>(Func<T, int, FrameworkElement> make) : IElementFactory
{
    private readonly Stack<Border> free = [];
    private readonly Dictionary<Border, Effect> alive = [];

    public UIElement GetElement(ElementFactoryGetArgs args)
    {
        var host = free.TryPop(out var used) ? used : new Border();
        var data = (Numbered<T>)args.Data;
        alive[host] = Effect.Root(() => host.Child = make(data.Item, data.Index));
        return host;
    }

    public void RecycleElement(ElementFactoryRecycleArgs args)
    {
        if (args.Element is not Border host || !alive.Remove(host, out var effect)) return;
        effect.Dispose();
        host.Child = null;
        free.Push(host);
    }
}

/// <summary>Lays its children side by side, and goes on below when it's full.</summary>
public sealed partial class Flow : Panel
{
    public double Spacing { get; set; }

    private Size Place(double width, bool arrange)
    {
        double x = 0, y = 0, row = 0, widest = 0;
        List<(UIElement Child, double X)> line = [];
        void Finish()
        {
            if (arrange) foreach (var (child, at) in line) child.Arrange(new(at, y + (row - child.DesiredSize.Height) / 2, child.DesiredSize.Width, child.DesiredSize.Height));
            line.Clear();
        }
        foreach (var child in Children)
        {
            var size = child.DesiredSize;
            if (size.Width == 0) continue;
            if (x > 0 && x + size.Width > width + 0.5)
            {
                Finish();
                y += row + Spacing;
                (x, row) = (0, 0);
            }
            line.Add((child, x));
            widest = Math.Max(widest, x + size.Width);
            x += size.Width + Spacing;
            row = Math.Max(row, size.Height);
        }
        Finish();
        return new(widest, y + row);
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (var child in Children) child.Measure(new(availableSize.Width, double.PositiveInfinity));
        return Place(availableSize.Width, false);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        Place(finalSize.Width, true);
        return finalSize;
    }
}

/// <summary>As wide as there's room for, and as high as that makes it.</summary>
public sealed partial class Shape : Panel
{
    /// <summary>Width divided by height.</summary>
    public double Ratio { get; init; }

    public static Shape Of(double ratio, UIElement child) => new Shape { Ratio = ratio }.With(s => s.Children.Add(child));
    public static Shape Poster(UIElement child) => Of(2 / 3.0, child);
    public static Shape Wide(UIElement child) => Of(16 / 9.0, child);

    protected override Size MeasureOverride(Size availableSize)
    {
        var width = double.IsFinite(availableSize.Width) ? availableSize.Width : 150;
        var size = new Size(width, width / Ratio);
        foreach (var child in Children) child.Measure(size);
        return size;
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        foreach (var child in Children) child.Arrange(new(0, 0, finalSize.Width, finalSize.Width / Ratio));
        return finalSize;
    }
}
