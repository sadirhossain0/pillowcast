using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Windows.UI.Text;

namespace Pillowcast;

/// <summary>How the app is laid out and coloured, chosen in Settings. The same three on every platform.</summary>
/// <param name="Bar">The sidebar.</param>
public record Look(string Key, string Title, Color Accent, Color Deep, Color Glow, Color Background, Color Surface, Color Bar)
{
    public static readonly Look Sidebar = new("sidebar", "Sidebar", Theme.Rgb(0x7FD1C7), Theme.Rgb(0x2F8F88), Theme.Rgb(0x9BE3C8), Theme.Rgb(0x1B2024), Theme.Rgb(0x232A2F), Theme.Rgb(0x14181B));
    public static readonly Look TopTen = new("topTen", "Top 10", Theme.Rgb(0xFFC062), Theme.Rgb(0xB9741A), Theme.Rgb(0xFFD894), Theme.Rgb(0x0A0B0E), Theme.Rgb(0x191B21), Theme.Rgb(0x111318));
    public static readonly Look Ember = new("ember", "Ember", Theme.Rgb(0xFF9466), Theme.Rgb(0xB64A20), Theme.Rgb(0xFFB487), Theme.Rgb(0x1A0F0E), Theme.Rgb(0x2C1B18), Theme.Rgb(0x251614));
    public static readonly Look[] All = [Sidebar, TopTen, Ember];
    public static Look Current => All.FirstOrDefault(l => l.Key == Prefs.String(Prefs.Look)) ?? Sidebar;

    public Brush Gradient => Theme.Gradient(true, (0, Accent), (1, Glow));
}

public static class Theme
{
    public static Color Rgb(uint rgb) => Argb(0xFF000000 | rgb);
    public static Color Argb(uint argb) => Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb);
    public static Color Fade(this Color c, double alpha) => Color.FromArgb((byte)Math.Round(alpha * 255), c.R, c.G, c.B);
    public static SolidColorBrush Brush(this Color c) => new(c);

    public static readonly Color White = Rgb(0xFFFFFF), Black = Rgb(0), Clear = Argb(0x00FFFFFF);
    public static readonly Color Card = Argb(0x0FFFFFFF), Hover = Argb(0x1FFFFFFF), Subtle = Argb(0x99FFFFFF), Faint = Argb(0x73FFFFFF);
    public static readonly Color Online = Rgb(0x5BD68A), Offline = Rgb(0xF26B6B);

    public static readonly FontWeight Medium = FontWeights.Medium, SemiBold = FontWeights.SemiBold, Bold = FontWeights.Bold, Heavy = FontWeights.ExtraBold;
    public static FontFamily Bebas => new("ms-appx:///Assets/BebasNeue.ttf#Bebas Neue");
    public static FontFamily Symbols => new("Segoe Fluent Icons,Segoe MDL2 Assets");

    public static LinearGradientBrush Gradient(bool across, params (double At, Color Color)[] stops)
    {
        var brush = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = across ? new(1, 0) : new(0, 1) };
        foreach (var (at, color) in stops) brush.GradientStops.Add(new() { Offset = at, Color = color });
        return brush;
    }

    // The colours of Windows' own controls: switches, sliders, menus, dialogs.

    private static readonly SolidColorBrush accent = new(), glow = new(), surface = new();

    public static void AddTo(ResourceDictionary resources)
    {
        void Use(Brush brush, params string[] keys)
        {
            foreach (var key in keys) resources[key] = brush;
        }
        Use(accent, "ToggleSwitchFillOn", "ToggleSwitchStrokeOn", "ToggleSwitchFillOnPressed", "ToggleSwitchStrokeOnPressed", "SliderTrackValueFill", "SliderTrackValueFillPointerOver",
            "SliderTrackValueFillPressed", "SliderThumbBackground", "SliderThumbBackgroundPointerOver", "SliderThumbBackgroundPressed", "AccentButtonBackground", "AccentButtonBackgroundPressed",
            "TextControlBorderBrushFocused", "TextControlSelectionHighlightColor", "HyperlinkButtonForeground", "HyperlinkButtonForegroundPressed", "ProgressRingForegroundThemeBrush",
            "ComboBoxItemPillFillBrush", "AccentFillColorDefaultBrush");
        Use(glow, "ToggleSwitchFillOnPointerOver", "ToggleSwitchStrokeOnPointerOver", "AccentButtonBackgroundPointerOver", "HyperlinkButtonForegroundPointerOver");
        Use(new SolidColorBrush(Black), "ToggleSwitchKnobFillOn", "ToggleSwitchKnobFillOnPointerOver", "ToggleSwitchKnobFillOnPressed", "AccentButtonForeground", "AccentButtonForegroundPointerOver", "AccentButtonForegroundPressed");
        Use(surface, "ContentDialogBackground", "ContentDialogTopOverlay", "ComboBoxDropDownBackground", "MenuFlyoutPresenterBackground", "ToolTipBackground", "ToolTipBackgroundBrush");
        Show();
    }

    /// <summary>Changes the colours of what's already on screen, too.</summary>
    public static void Show()
    {
        var look = Look.Current;
        accent.Color = look.Accent;
        glow.Color = look.Glow;
        surface.Color = look.Surface;
    }
}

/// <summary>Symbols from the font Windows comes with.</summary>
public static class Icons
{
    public const string Home = "\uE80F", Search = "\uE721", Moon = "\uE708", List = "\uE8FD", Settings = "\uE713", Refresh = "\uE72C", Person = "\uE77B", People = "\uE716",
        Back = "\uE72B", More = "\uE712", Play = "\uE768", Pause = "\uE769", Info = "\uE946", Check = "\uE73E", Close = "\uE711", Next = "\uE893", Movie = "\uE8B2", Tv = "\uE7F4",
        Volume = "\uE767", VolumeLow = "\uE993", Mute = "\uE74F", Captions = "\uE7F0", Speed = "\uEC4A", FullScreen = "\uE740", ExitFullScreen = "\uE73F", Mini = "\uEE49", Expand = "\uEE47",
        ClickThrough = "\uE7C9", Download = "\uE896", Offline = "\uF384", Hidden = "\uED1A", Shuffle = "\uE8B1", Lock = "\uE72E", Edit = "\uE70F", Delete = "\uE74D", Sync = "\uE895",
        History = "\uE81C", Sun = "\uE706", Dim = "\uEC8A", Block = "\uECE4", Link = "\uE71B", Chart = "\uE9D2", Server = "\uE968", Keyboard = "\uE765", Right = "\uE76C", Left = "\uE76B",
        SignOut = "\uF3B1", SignIn = "\uE72A", Copy = "\uE8C8", Back10 = "\uED3C", Forward30 = "\uED3D", Restart = "\uE777", Error = "\uE783", Pin = "\uE718", Clock = "\uE823";
}
