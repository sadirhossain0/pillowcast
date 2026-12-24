using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.ApplicationModel.DataTransfer;
using static Pillowcast.Kit;

namespace Pillowcast;

/// <summary>Starting up, signing in, and anything that went wrong before the libraries appear.</summary>
public static class SignInScreen
{
    public static UIElement Build(Ui ui)
    {
        var app = ui.App;
        var body = Live(() => app.Phase switch
        {
            Phase.AwaitingApproval => Waiting(app),
            Phase.Starting or Phase.Loading => Status(app.Message.Length > 0 ? app.Message : "Starting…", loading: true),
            Phase.Failed => Failed(app),
            _ => Welcome(app),
        });
        body.MaxWidth = 500;
        return Scroll(body.Middle()).With(s => s.VerticalContentAlignment = VerticalAlignment.Center);
    }

    private static T Center<T>(T element) where T : FrameworkElement
    {
        element.HorizontalAlignment = HorizontalAlignment.Center;
        return element;
    }

    private static StackPanel Welcome(AppModel app) => Column(14,
        Center(Logo(96)),
        Label("Pillowcast", 38, weight: Theme.Heavy).Centered(),
        Label("Your Plex library, made for falling asleep to a show.", 16, Theme.Subtle).Centered(),
        Center(Primary("Sign in with Plex", Icons.SignIn, () => app.SignIn().Go())).Margin(0, 18, 0, 0),
        Label("You sign in on plex.tv in your browser, so Pillowcast never sees your password.", 13, Theme.Faint).Centered()).With(c => c.Padding = new(32));

    private static StackPanel Waiting(AppModel app) => Column(16,
        Center(Logo(72)),
        Center(Ring(28)),
        Label("Finish signing in on plex.tv", 20, weight: Theme.Bold).Centered(),
        Label("Your browser opened the Plex sign-in page. Pillowcast continues on its own once you're signed in.", 14, Theme.Subtle).Centered(),
        Center(Row(12,
            app.AuthURL is not { } url ? null : Secondary("Copy Sign-in Link", Icons.Copy, () =>
            {
                var package = new DataPackage();
                package.SetText(url);
                Clipboard.SetContent(package);
                app.Say("Copied. Paste it into your browser.");
            }),
            Secondary("Cancel", Icons.Close, app.CancelSignIn)))).With(c => c.Padding = new(32));

    private static StackPanel Failed(AppModel app) => Column(18,
        Center(Icon(Icons.Offline, 52, Theme.Faint)),
        Label(app.Message, 16).Centered(),
        Center(Row(12,
            Primary("Try Again", Icons.Refresh, () => (app.IsSignedIn ? app.LoadServers() : app.SignIn()).Go()),
            app.IsSignedIn ? Secondary("Sign Out", Icons.SignOut, app.SignOut) : null))).With(c => c.Padding = new(32));
}
