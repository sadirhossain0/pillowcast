using System.Text.Json.Nodes;

namespace Pillowcast;

/// <summary>One of the account's servers and how connecting to it went.</summary>
public sealed class ServerState(PlexResource resource) : Model
{
    public PlexResource Resource => resource;
    public PlexServer? Connection { get => Get(field); set => Set(ref field, value); }
    public List<PlexLibrary> Libraries { get => Get(field); set => Set(ref field, value); } = [];
    public bool IsConnecting { get => Get(field); set => Set(ref field, value); } = true;
    public string? Error { get => Get(field); set => Set(ref field, value); }
    public string Id => resource.ClientIdentifier;
    public string Name => resource.Name;
    public bool IsOnline => Connection != null;
}

public enum Phase { Starting, SignedOut, AwaitingApproval, Loading, Ready, Failed }

/// <summary>Sign-in, servers, libraries and profiles: everything the browsing screens need.</summary>
public sealed class AppModel(ISecretStore secrets, Func<IEngine> newEngine, Action<string> openBrowser) : Model
{
    private const string TokenKey = "plex-user-token";
    private const string ProfileTokenKey = "plex-profile-token";
    private const string ActiveProfileKey = "activeProfileUUID";
    private const string ServerURIsKey = "serverURIs";

    public Phase Phase { get => Get(field); private set => Set(ref field, value); }
    public string Message { get => Get(field); private set => Set(ref field, value); } = "";
    /// <summary>While signing in: the page the browser was sent to.</summary>
    public string? AuthURL { get => Get(field); private set => Set(ref field, value); }
    public PlexUser? User { get => Get(field); private set => Set(ref field, value); }
    public List<ServerState> Servers { get => Get(field); private set => Set(ref field, value); } = [];
    public List<PlexHomeUser> Profiles { get => Get(field); private set => Set(ref field, value); } = [];
    private string? ActiveProfileUUID { get => Get(field); set => Set(ref field, value); }
    /// <summary>Goes up to make screens reload what they show.</summary>
    public int RefreshID { get => Get(field); private set => Set(ref field, value); }
    /// <summary>The player that's open. Only one plays at a time.</summary>
    public PlayerController? Player { get => Get(field); private set => Set(ref field, value); }

    /// <summary>A message to show once, such as a link that wasn't understood.</summary>
    public event Action<string> Notice = _ => { };

    private (SleepCommand Command, long At)? pendingSleep;
    private string? token, accountToken;
    private CancellationTokenSource? signingIn;
    /// <summary>Goes up when the account or profile changes, so answers for the one before are ignored.</summary>
    private int session;

    public List<PlexServer> ConnectedServers => [.. Servers.Select(s => s.Connection).OfType<PlexServer>()];
    /// <summary>Servers that didn't answer (not those still connecting).</summary>
    public List<ServerState> OfflineServers => [.. Servers.Where(s => !s.IsOnline && !s.IsConnecting)];
    public List<PlexLibrary> Libraries => [.. Servers.SelectMany(s => s.Libraries)];
    public bool HasSeveralServers => Servers.Count > 1;
    public bool IsSignedIn => token != null;

    public PlexServer? ServerById(string? id) => string.IsNullOrEmpty(id) ? ConnectedServers.FirstOrDefault() : ConnectedServers.FirstOrDefault(s => s.MachineID == id);
    public PlexServer? ServerFor(PlexItem item) => ServerById(item.ServerID);
    public string? ServerName(string id) => Servers.FirstOrDefault(s => s.Id == id)?.Name;
    public void Say(string text) => Notice(text);

    private void Show(Phase phase, string message = "")
    {
        Message = message;
        Phase = phase;
    }

    // Sign-in

    /// <summary>Reads the saved sign-in, then connects. Called once at launch.</summary>
    public async Task Bootstrap()
    {
        accountToken = secrets.Read(TokenKey) is { Length: > 0 } t ? t : null;
        if (accountToken == null)
        {
            Show(Phase.SignedOut);
            return;
        }
        ActiveProfileUUID = Prefs.StringOrNull(ActiveProfileKey);
        var profileToken = ActiveProfileUUID == null ? null : secrets.Read(ProfileTokenKey);
        token = profileToken ?? accountToken;
        if (profileToken == null) ActiveProfileUUID = null;
        await LoadServers();
    }

    /// <summary>Starts sign-in: a browser opens at plex.tv, and this waits until it's done there.</summary>
    public async Task SignIn()
    {
        signingIn?.Cancel();
        var mine = signingIn = new CancellationTokenSource();
        PlexPin pin;
        try { pin = await PlexTV.CreatePin(); }
        catch (PlexException e)
        {
            if (!mine.IsCancellationRequested) Show(Phase.Failed, $"Couldn't start signing in. {e.Message}");
            return;
        }
        if (mine.IsCancellationRequested) return;
        AuthURL = PlexTV.AuthURL(pin.Code);
        Show(Phase.AwaitingApproval);
        openBrowser(AuthURL);
        var end = Time.Ticks + 15 * 60_000;
        string? found = null;
        while (string.IsNullOrEmpty(found) && Time.Ticks < end)
        {
            await Time.Delay(2000, mine.Token);
            try { found = (await PlexTV.CheckPin(pin.Id)).AuthToken; }
            catch (PlexException) { }
            mine.Token.ThrowIfCancellationRequested();
        }
        AuthURL = null;
        if (string.IsNullOrEmpty(found))
        {
            Show(Phase.SignedOut);
            return;
        }
        secrets.Write(TokenKey, found);
        token = accountToken = found;
        await LoadServers();
    }

    public void CancelSignIn()
    {
        signingIn?.Cancel();
        AuthURL = null;
        Show(Phase.SignedOut);
    }

    public void SignOut()
    {
        signingIn?.Cancel();
        session++;
        ClosePlayer();
        secrets.Delete(TokenKey);
        ClearProfile();
        token = accountToken = null;
        User = null;
        Servers = [];
        Profiles = [];
        Show(Phase.SignedOut);
    }

    // Servers

    /// <summary>Finds the account's servers and connects to all at once. Opens as soon as the first answers.</summary>
    public async Task LoadServers()
    {
        if (token is not { } mine)
        {
            Show(Phase.SignedOut);
            return;
        }
        var now = ++session;
        Show(Phase.Loading, "Finding your Plex servers…");
        List<PlexResource> resources;
        try
        {
            var account = PlexTV.User(mine).OrNull();
            resources = [.. (await PlexTV.Resources(mine)).Where(r => r.IsServer)];
            var user = await account;
            if (now != session) return;
            User = user;
        }
        catch (PlexException e)
        {
            if (now != session) return;
            if (e.Status is not (401 or 422)) Show(Phase.Failed, $"Couldn't reach plex.tv. {e.Message}");
            else if (ActiveProfileUUID == null) SignOut();
            else
            {
                ClearProfile();
                token = accountToken;
                await LoadServers();
            }
            return;
        }
        LoadProfiles(now).Go();

        if (resources.Count == 0)
        {
            Show(Phase.Failed, "No Plex Media Servers are linked to this account.");
            return;
        }
        Servers = [.. resources.OrderBy(r => !r.Owned).ThenBy(r => r.Name, StringComparer.OrdinalIgnoreCase).Select(r => new ServerState(r))];
        Show(Phase.Loading, Servers.Count == 1 ? $"Connecting to {Servers[0].Name}…" : $"Connecting to your {Servers.Count} servers…");

        var saved = Json.Parse(Prefs.String(ServerURIsKey) is { Length: > 0 } s ? s : "{}") as JsonObject ?? [];
        await Task.WhenAll(Servers.Select(async state =>
        {
            await Connect(state, mine, saved.Str(state.Id));
            if (now != session || state.Connection is not { } connection) return;
            saved[state.Id] = connection.BaseURL;
            if (Phase == Phase.Loading) Show(Phase.Ready);
            Refresh();
        }));
        if (now != session) return;
        Prefs.Set(ServerURIsKey, saved.ToJsonString());
        if (ConnectedServers.Count == 0 && Phase == Phase.Loading)
            Show(Phase.Failed, $"Couldn't reach {string.Join(" and ", Servers.Select(s => s.Name))}. {Servers[0].Error}");
    }

    private async Task LoadProfiles(int now)
    {
        if (accountToken is not { } account || await PlexTV.HomeUsers(account).OrNull() is not { } found) return;
        if (now == session) Profiles = found;
    }

    private static async Task Connect(ServerState state, string token, string? preferred)
    {
        state.IsConnecting = true;
        state.Error = null;
        try
        {
            var connection = await PlexConnector.Connect(state.Resource, token, preferred);
            state.Libraries = [.. (await connection.Libraries()).Where(l => l.IsVideo)];
            state.Connection = connection;
        }
        catch (PlexException e)
        {
            state.Connection = null;
            state.Libraries = [];
            state.Error = e.Message;
        }
        finally { state.IsConnecting = false; }
    }

    /// <summary>Tries a server that didn't answer again.</summary>
    public async Task Reconnect(string id)
    {
        if (token is not { } mine || Servers.FirstOrDefault(s => s.Id == id) is not { } state) return;
        await Connect(state, mine, null);
        if (state.IsOnline && Phase == Phase.Failed) Show(Phase.Ready);
        Refresh();
    }

    /// <summary>The server, if it answers now. Looks for it again when it doesn't: its address can have changed.</summary>
    public async Task<PlexServer?> FreshServer(string id)
    {
        if (ServerById(id) is { } known && await known.IsReachable()) return known;
        await Reconnect(id);
        return ServerById(id);
    }

    /// <summary>The computer woke up: the network can be another one, and takes a moment to come back.</summary>
    public async Task CameBack()
    {
        if (Phase != Phase.Ready) return;
        foreach (var wait in new[] { 0, 3, 5, 10, 20 })
        {
            await Time.Delay(wait * 1000);
            if (token == null || (await Servers.Gather(s => FreshServer(s.Id))).All(s => s != null)) return;
        }
    }

    // Plex Home profiles

    /// <summary>The profile in use: the one switched to, else the account's own.</summary>
    public PlexHomeUser? ActiveProfile => Profiles.FirstOrDefault(p => p.Uuid == ActiveProfileUUID) ?? Profiles.FirstOrDefault(p => p.IsAdmin);

    /// <summary>Switches profile. Throws with a readable message when a PIN is missing or wrong.</summary>
    public async Task SwitchProfile(PlexHomeUser profile, string? pin)
    {
        if (accountToken is not { } account) return;
        var profileToken = await PlexTV.SwitchHomeUser(profile, pin, account);
        ClosePlayer();
        if (profile.IsAdmin) ClearProfile();
        else
        {
            secrets.Write(ProfileTokenKey, profileToken);
            Prefs.Set(ActiveProfileKey, profile.Uuid);
        }
        ActiveProfileUUID = profile.Uuid;
        token = profile.IsAdmin ? account : profileToken;
        Servers = [];
        LoadServers().Go();
    }

    private void ClearProfile()
    {
        secrets.Delete(ProfileTokenKey);
        Prefs.Remove(ActiveProfileKey);
        ActiveProfileUUID = null;
    }

    // Library actions

    public void Refresh() => RefreshID++;

    /// <summary>Runs a change on a server, then says how it went.</summary>
    public async Task<bool> Attempt(Func<Task> work, string? success = null)
    {
        try
        {
            await work();
            if (success != null) Say(success);
            return true;
        }
        catch (PlexException e)
        {
            Say(e.Message);
            return false;
        }
    }

    public async Task SetWatched(PlexItem item, bool watched)
    {
        await Attempt(() => ServerFor(item)?.SetWatched(item.RatingKey, watched) ?? Task.CompletedTask);
        Refresh();
    }

    /// <summary>For a show or season, the episode Play should start: the one in progress, else the first unwatched.</summary>
    private async Task<PlexItem?> EpisodeToPlay(PlexItem item)
    {
        if (ServerFor(item) is not { } server) return null;
        var episodes = await (item.Type == "season" ? server.Children(item.RatingKey) : server.AllLeaves(item.RatingKey));
        return episodes.FirstOrDefault(e => e.Progress != null) ?? episodes.FirstOrDefault(e => !e.IsWatched) ?? episodes.FirstOrDefault();
    }

    /// <summary>What Play means for any item: a video itself, a show's next episode, a playlist's first item.</summary>
    private async Task<PlayRequest?> RequestFor(PlexItem item, bool isPrivate)
    {
        if (item.IsPlayable) return new(item, isPrivate);
        if (item.IsContainer) return await EpisodeToPlay(item) is { } episode ? new(episode, isPrivate) : null;
        if (!item.IsPlaylist || ServerFor(item) is not { } server) return null;
        return (await server.PlaylistItems(item.RatingKey)).FirstOrDefault(i => i.IsPlayable) is { } first ? new(first, isPrivate) { PlaylistKey = item.RatingKey } : null;
    }

    // Playing

    public Task Play(PlexItem item, bool isPrivate = false) => Attempt(async () =>
    {
        if (await RequestFor(item, isPrivate) is { } request) Play(request); else Say("There's nothing to play here yet.");
    });

    /// <summary>Opens the player. A new request replaces what's playing.</summary>
    public void Play(PlayRequest request)
    {
        Player?.Close();
        if (request.Sleep == null && pendingSleep is { } pending && Time.Now - pending.At < 120_000) request = request with { Sleep = pending.Command };
        pendingSleep = null;
        var player = new PlayerController(this, newEngine());
        Player = player;
        player.Load(request);
    }

    public void ClosePlayer()
    {
        if (Player is not { } player) return;
        player.Close();
        Player = null;
        RefreshLater().Go();
    }

    /// <summary>Waits a moment so the server has saved the final position.</summary>
    private async Task RefreshLater()
    {
        await Time.Delay(1500);
        Refresh();
    }

    /// <summary>
    /// Plays from the last moment you were awake. Unless you said they count, the videos you slept through go back to
    /// unwatched first.
    /// </summary>
    public async Task ResumeDoze(DozeRecord record)
    {
        if (record.NeedsAnswer) await SleepJournal.Shared.KeepUnwatched(record, ServerById);
        SleepJournal.Shared.Update(record.Id, r => r with { Answered = true, BannerDismissed = true });
        Play(new PlayRequest(record.Item.RatingKey, record.Item.ServerID) { StartAt = record.Position });
    }

    // Links

    /// <summary>Waits, while starting up, until a server is connected. False when that won't happen.</summary>
    private async Task<bool> WaitUntilReady()
    {
        for (var i = 0; i < 120 && Phase is Phase.Starting or Phase.Loading; i++) await Time.Delay(250);
        if (Phase == Phase.Ready) return true;
        Say("Pillowcast isn't connected to Plex yet. Sign in, then try the link again.");
        return false;
    }

    /// <summary>What a link means: a show's next episode, or the best-matching title.</summary>
    private async Task<PlexItem?> Find(string text, bool showsOnly)
    {
        var results = (await ConnectedServers.Gather(s => s.Search(text))).SelectMany(r => r).Where(i => !showsOnly || i.Type == "show").ToList();
        var pick = results.FirstOrDefault(i => i.Title.Equals(text, StringComparison.OrdinalIgnoreCase)) ?? results.FirstOrDefault();
        return pick is { IsContainer: true } ? await EpisodeToPlay(pick) : pick;
    }

    /// <summary>Carries out a pillowcast:// link.</summary>
    public async Task Open(string url)
    {
        switch (ShortcutLink.Parse(url))
        {
            case null: Say($"Pillowcast doesn't understand the link “{url}”."); break;
            case ShortcutLink.SetSleep(var command) when Player is { } player:
                command.Apply(player.SleepTimer);
                player.Flash(command.Confirmation);
                break;
            case ShortcutLink.SetSleep(var command): pendingSleep = (command, Time.Now); break;
            case ShortcutLink.Pause: Player?.Pause(); break;
            case ShortcutLink.Resume: Player?.Play(); break;
            case ShortcutLink.Toggle: Player?.TogglePlayPause(); break;
            case ShortcutLink.Mix when SleepMix.Shared.Shows.Count == 0: Say("Your Sleep Mix is empty. Pick a few comfort shows under Sleep Mix first."); break;
            case ShortcutLink.Mix mix:
                if (await WaitUntilReady()) Play(PlayRequest.Mix(mix.Minutes ?? Prefs.Int(Prefs.MixMinutes)));
                break;
            case ShortcutLink.Play link:
                if (!await WaitUntilReady()) break;
                await Attempt(async () =>
                {
                    if (await Find(link.Query, link.ShowsOnly) is { } item) Play(new PlayRequest(item, link.IsPrivate) { Sleep = link.Sleep });
                    else Say($"Couldn't find “{link.Query}” on your Plex servers.");
                });
                break;
        }
    }
}
