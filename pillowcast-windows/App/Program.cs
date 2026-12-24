using System.IO.Pipes;
using System.Reflection;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.XamlTypeInfo;
using Microsoft.Win32;

namespace Pillowcast;

public static class Program
{
    /// <summary>Settings, the sign-in and downloaded updates. The same folder the app before this one used.</summary>
    public static string DataFolder { get; private set; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Pillowcast", "Pillowcast");

    [STAThread]
    public static int Main(string[] args)
    {
        PlexIdentity.Version = typeof(Program).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? PlexIdentity.Version;
        var link = args.FirstOrDefault(a => a.StartsWith("pillowcast:", StringComparison.OrdinalIgnoreCase));
#if UITEST
        DataFolder = UITest.Prepare(args);
        OneAtATime? only = null;
#else
        using var only = new OneAtATime();
        if (!only.IsFirst)
        {
            // Already open: hand over the link and let that one come to the front.
            only.Tell(link ?? "");
            return 0;
        }
#endif
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Report(e.ExceptionObject);
        Prefs.Load(DataFolder);
        SleepJournal.Load();
        SleepStats.Load();
        SleepMix.Load();
        var updater = new Updater(PlexIdentity.Version, Path.Combine(DataFolder, "updates"));
#if !UITEST
        // An update downloaded last time installs now, and Pillowcast reopens as the new version.
        if (updater.InstallStaged()) return 0;
        Updater.RemoveOldApp(AppContext.BaseDirectory);
        RegisterLinks();
#endif
        Computer.IdleSeconds = Native.IdleSeconds;
        Computer.KeepAwake = Native.KeepAwake;
        Computer.TurnOffDisplay = Native.TurnOffDisplay;
        Computer.Sleep = Native.Sleep;

        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(p =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App(updater, only, link);
        });
        Prefs.Flush();
        Http.Finish(2000);
        return Environment.ExitCode;
    }

    /// <summary>Notes what went wrong in the data folder, for a bug report.</summary>
    public static void Report(object problem)
    {
        try { File.WriteAllText(Path.Combine(DataFolder, "crash.txt"), $"Pillowcast {PlexIdentity.Version}, {DateTime.Now}\n{Environment.OSVersion}\n\n{problem}\n"); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

#if !UITEST
    /// <summary>pillowcast:// links open this copy of the app, for this person only.</summary>
    private static void RegisterLinks()
    {
        try
        {
            var exe = Environment.ProcessPath;
            using var root = Registry.CurrentUser.CreateSubKey(@"Software\Classes\pillowcast");
            root.SetValue("", "URL:Pillowcast");
            root.SetValue("URL Protocol", "");
            using var icon = root.CreateSubKey("DefaultIcon");
            icon.SetValue("", $"\"{exe}\",0");
            using var command = root.CreateSubKey(@"shell\open\command");
            command.SetValue("", $"\"{exe}\" \"%1\"");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
    }
#endif
}

/// <summary>Only one Pillowcast runs at a time for each person. Opening it again, or a link, goes to the one that's open.</summary>
public sealed partial class OneAtATime : IDisposable
{
    private static readonly string name = $"Pillowcast-{Environment.UserDomainName}-{Environment.UserName}";
    private readonly Mutex mutex;
    public bool IsFirst { get; }

    public OneAtATime()
    {
        mutex = new Mutex(true, $@"Local\{name}", out var first);
        IsFirst = first;
    }

    public void Tell(string link)
    {
        try
        {
            using var pipe = new NamedPipeClientStream(".", name, PipeDirection.Out, PipeOptions.CurrentUserOnly);
            pipe.Connect(5000);
            // Windows only lets the program in front give that place away.
            _ = Native.AllowSetForegroundWindow(-1);
            using var writer = new StreamWriter(pipe);
            writer.Write(link);
        }
        catch (Exception e) when (e is IOException or TimeoutException or UnauthorizedAccessException) { }
    }

    /// <summary><paramref name="opened"/> is told of every link; an empty one means only that it was opened again.</summary>
    public async Task Listen(Action<string> opened)
    {
        while (true)
        {
            string link;
            try
            {
                using var pipe = new NamedPipeServerStream(name, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                await pipe.WaitForConnectionAsync();
                using var reader = new StreamReader(pipe);
                link = await reader.ReadToEndAsync();
            }
            catch (IOException)
            {
                await Task.Delay(1000);
                continue;
            }
            catch (UnauthorizedAccessException) { return; }
            opened(link);
        }
    }

    public void Dispose() => mutex.Dispose();
}

/// <summary>There are no XAML files, so what they would have set up is done here.</summary>
public sealed partial class App : Application, IXamlMetadataProvider
{
    private readonly XamlControlsXamlMetaDataProvider types;
    private readonly Updater updater;
    private readonly OneAtATime? only;
    private readonly string? link;
    private MainWindow? window;

    public App(Updater updater, OneAtATime? only, string? link)
    {
        (this.updater, this.only, this.link) = (updater, only, link);
        XamlControlsXamlMetaDataProvider.Initialize();
        types = new();
        RequestedTheme = ApplicationTheme.Dark;
        UnhandledException += (_, e) => Program.Report(e.Exception);
    }

    public IXamlType GetXamlType(Type type) => types.GetXamlType(type);
    public IXamlType GetXamlType(string fullName) => types.GetXamlType(fullName);
    public XmlnsDefinition[] GetXmlnsDefinitions() => types.GetXmlnsDefinitions();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        Resources.MergedDictionaries.Add(new XamlControlsResources());
        Theme.AddTo(Resources);
        ISecretStore secrets = new WindowsSecrets(Program.DataFolder);
        window = new MainWindow(updater, secrets);
        window.Activate();
#if UITEST
        UITest.Run(window).Go();
#else
        updater.KeepChecking().Go();
        window.App.Bootstrap().Go();
#endif
        if (link != null) window.App.Open(link).Go();
        only?.Listen(opened =>
        {
            window.ComeToFront();
            if (opened.Length > 0) window.App.Open(opened).Go();
        }).Go();
    }
}
