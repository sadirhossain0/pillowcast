namespace Pillowcast;

/// <summary>Plays one video at a time from Plex, with the sleep timer and everything around falling asleep.</summary>
public sealed class PlayerController : Model, IEngineListener
{
    public static readonly double[] Speeds = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2];

    /// <summary>Plex drops a stream nobody has read for a few minutes, so a long pause means opening it again.</summary>
    public const long ReconnectAfterPause = 2 * 60_000;

    /// <summary>A gap this long between two ticks means the computer was asleep.</summary>
    private const long Asleep = 30_000;

    private readonly AppModel app;
    private readonly CancellationTokenSource life = new();
    public IEngine Engine { get; }
    public SleepTimer SleepTimer { get; } = new();

    public PlexItem? Item { get => Get(field); private set => Set(ref field, value); }
    public bool IsPlaying { get => Get(field); private set => Set(ref field, value); }
    public bool IsBuffering { get => Get(field); private set => Set(ref field, value); } = true;
    /// <summary>Seconds.</summary>
    public double CurrentTime { get => Get(field); private set => Set(ref field, value); }
    public double Duration { get => Get(field); private set => Set(ref field, value); }
    public string? ErrorMessage { get => Get(field); private set => Set(ref field, value); }
    public (int Width, int Height) VideoSize { get => Get(field); private set => Set(ref field, value); } = (16, 9);
    public bool IsTranscoding { get; private set; }

    public int? SelectedAudio { get => Get(field); private set => Set(ref field, value); }
    public int? SelectedSubtitle { get => Get(field); private set => Set(ref field, value); }
    public List<PlexStream> AudioStreams => Item?.Part?.AudioStreams ?? [];
    public List<PlexStream> SubtitleStreams => Item?.Part?.SubtitleStreams ?? [];

    public PlexItem? NextItem { get => Get(field); private set => Set(ref field, value); }
    public int? UpNextSecondsLeft { get => Get(field); private set => Set(ref field, value); }
    public bool PausedBySleepTimer { get => Get(field); private set => Set(ref field, value); }
    public PlexMarker? ActiveMarker { get => Get(field); private set => Set(ref field, value); }
    public double Speed { get => Get(field); private set => Set(ref field, value); } = 1;
    public PreviewThumbnails? Previews { get => Get(field); private set => Set(ref field, value); }

    /// <summary>0 to 1. The sleep timer's fade comes on top of it.</summary>
    public double Volume { get => Get(field); private set => Set(ref field, value); } = Math.Clamp(Effect.Untracked(() => Prefs.Double(Prefs.Volume)) / 100, 0, 1);
    public bool IsMuted { get => Get(field); private set => Set(ref field, value); }

    /// <summary>Nothing is reported to the server: watch history and Continue Watching stay as they were.</summary>
    public bool IsPrivate { get => Get(field); private set => Set(ref field, value); }
    public bool IsSleepMix { get => Get(field); private set => Set(ref field, value); }

    /// <summary>The one show being shuffled, or null for the Sleep Mix list.</summary>
    private MixShow? shuffled;
    public string MixLabel => shuffled == null ? "Sleep Mix" : "Shuffle";

    /// <summary>The screen goes dark while the sound plays on.</summary>
    public bool IsScreenDimmed { get => Get(field); private set => Set(ref field, value); }
    /// <summary>Seconds left before "Still watching?" pauses; null when not asking.</summary>
    public int? StillWatchingLeft { get => Get(field); private set => Set(ref field, value); }
    /// <summary>Where you were last awake, when the timer stopped playback with nobody around.</summary>
    public DozeRecord? LastDoze { get => Get(field); private set => Set(ref field, value); }
    /// <summary>A short message over the video.</summary>
    public string? Toast { get => Get(field); private set => Set(ref field, value); }
    /// <summary>0 to 1: how dim and warm the bedtime look makes the picture.</summary>
    public double BedtimeLevel { get => Get(field); private set { if (Set(ref field, value)) Engine.SetBedtimeLevel(value); } }
    public bool IsScrubbing { get; set; }

    public string Title => Item is not { } i ? "" : i.IsEpisode ? i.GrandparentTitle ?? i.Title : i.Title;
    public string Subtitle => Item is not { } i ? "" : i.IsEpisode ? $"{i.EpisodeCode} — {i.Title}" : $"{i.Year}";

    private bool closed;
    private PlexServer? server;
    private string session = NewSession();
    private bool forceTranscode;
    private double startedFrom;
    /// <summary>When this stream was paused; null while it plays, and until it first has.</summary>
    private long? pausedAt;
    private bool streamLost;
    private readonly StallWatch stall = new();
    private double lastPosition;
    /// <summary>You or the sleep timer paused it, rather than the stream stopping.</summary>
    private bool pauseRequested;
    /// <summary>This stream has played, so if it fails, it's the connection and not the file.</summary>
    private bool hasPlayed;
    private readonly Recovery recovery = new();
    private CancellationTokenSource? recovering, upNext, toasting;
    private double? earlyEnd;
    private long lastTick = Time.Ticks;
    private long lastReport;
    private readonly HashSet<int> autoSkipped = [];
    private string? playlistKey;
    private double timerFade = 1, idleFade = 1;
    private long? stillWatchingDeadline;
    private PlexItem? awakeItem;
    private double awakePosition;
    private readonly List<PlexItem> startedWhileIdle = [];
    /// <summary>No position reports for this item until you press play: it played on while you slept.</summary>
    private string? quietKey;
    private readonly Dictionary<string, List<PlexItem>> mixEpisodes = [];
    private readonly Queue<string> mixRecent = [];
    private long endedAt = -1000;
    /// <summary>When this night's watching began, or the sleep timer was last set: for <see cref="SleepStats"/>.</summary>
    private long bedtimeStart = Time.Now;
    private Task savingTracks = Task.CompletedTask;

    private static string NewSession() => Guid.NewGuid().ToString();

    public PlayerController(AppModel app, IEngine engine)
    {
        this.app = app;
        Engine = engine;
        engine.Listener = this;
        SleepTimer.OnTick = SleepTick;
        SleepTimer.OnFire = SleepTimerFired;
        SleepTimer.OnStart = SleepTimerStarted;
        Idle.Note();
        Ticking().Go();
    }

    private async Task Ticking()
    {
        while (true)
        {
            await Time.Delay(500, life.Token);
            if (closed) return;
            Tick();
        }
    }

    private CancellationTokenSource Job(CancellationTokenSource? old)
    {
        old?.Cancel();
        return CancellationTokenSource.CreateLinkedTokenSource(life.Token);
    }

    // Loading

    public void Load(PlayRequest request)
    {
        IsPrivate = request.IsPrivate;
        request.Sleep?.Apply(SleepTimer);
        if (request.StartDimmed) ToggleScreenDimmed();
        if (request.SleepMix || request.ShuffleShow != null)
        {
            shuffled = request.ShuffleShow;
            IsSleepMix = IsPrivate = true;
            StartSleepMix().Go();
            return;
        }
        if (app.ServerById(request.ServerID) is not { } target)
        {
            Fail("Pillowcast isn't connected to a Plex server.");
            return;
        }
        playlistKey = request.PlaylistKey;
        Open(target, request.RatingKey, i => request.StartAt ?? (request.Resume ? (i.ViewOffset ?? 0) / 1000.0 : 0)).Go();
    }

    private async Task Open(PlexServer target, string ratingKey, Func<PlexItem, double> from)
    {
        IsBuffering = true;
        ErrorMessage = null;
        try
        {
            var full = await target.Metadata(ratingKey);
            if (!closed) Begin(full, from(full), target);
        }
        catch (PlexException e) { Fail(e.Message); }
    }

    private void Begin(PlexItem item, double resumeAt, PlexServer on)
    {
        FinishSession();
        StopRecovery();
        earlyEnd = null;
        quietKey = null;
        server = on;
        Item = item;
        ErrorMessage = null;
        ActiveMarker = null;
        Previews = null;
        autoSkipped.Clear();
        forceTranscode = false;
        SelectedAudio = (AudioStreams.Find(s => s.Selected) ?? AudioStreams.Find(s => s.IsDefault) ?? AudioStreams.FirstOrDefault())?.Id;
        SelectedSubtitle = SleepTimer.IsActive && Prefs.Bool(Prefs.HideSubtitles) ? null : SubtitleStreams.Find(s => s.Selected)?.Id;
        Duration = (item.Duration ?? item.Media.FirstOrDefault()?.Duration ?? 0) / 1000.0;
        CurrentTime = resumeAt;
        // Started by hand, you're awake; started by autoplay with nobody around, maybe not.
        if (Idle.Seconds < 10) NoteAwake(); else startedWhileIdle.Add(item);
        StartStream();
        LoadNextItem(item).Go();
        LoadPreviews(item).Go();
    }

    private async Task LoadPreviews(PlexItem of)
    {
        if (of.Part is not { HasPreviewThumbnails: true } part || server is not { } from) return;
        if (await from.PreviewThumbnails(part.Id).OrNull() is { } data && Item?.Id == of.Id) Previews = PreviewThumbnails.Parse(data);
    }

    private void StartStream()
    {
        if (server is not { } from || Item is not { } current) return;
        session = NewSession();
        var direct = current.Part is { } part ? from.DirectPlayURL(part) : null;
        var quality = StreamQuality.Current;
        // The transcoder is only for a lower quality, or a file that doesn't play here.
        IsTranscoding = direct == null || quality != StreamQuality.Original || forceTranscode;
        IsBuffering = true;
        pausedAt = null;
        streamLost = false;
        pauseRequested = false;
        hasPlayed = false;
        stall.Reset();
        startedFrom = CurrentTime > 3 ? CurrentTime : 0;
        Computer.KeepAwake(true);
        ApplyVolume();
        Engine.SetSpeed(Speed);
        Engine.Open(new Stream(IsTranscoding ? from.TranscodeURL(current.RatingKey, session, quality) : direct!, from.StreamHeaders(session), startedFrom, AudioIndex(), SubtitleChoice()));
    }

    private void Fail(string message)
    {
        if (closed) return;
        IsBuffering = false;
        ErrorMessage = message;
        Computer.KeepAwake(false);
    }

    // Tracks

    /// <summary>The server puts the chosen sound in a transcoded stream by itself.</summary>
    private int? AudioIndex() => !IsTranscoding && AudioStreams.FindIndex(s => s.Id == SelectedAudio) is >= 0 and var i ? i : null;

    private Subtitle SubtitleChoice()
    {
        if (SubtitleStreams.Find(s => s.Id == SelectedSubtitle) is not { } chosen) return new Subtitle.Off();
        if (IsTranscoding) return new Subtitle.Inside(0);
        if (chosen.IsExternal) return new Subtitle.File(server!.Url(chosen.Key!, includeToken: true));
        return new Subtitle.Inside(SubtitleStreams.Where(s => !s.IsExternal).ToList().IndexOf(chosen));
    }

    public void SelectAudio(int id)
    {
        if (id == SelectedAudio) return;
        SelectedAudio = id;
        TracksChanged(audio: id);
    }

    /// <summary>null turns subtitles off.</summary>
    public void SelectSubtitle(int? id)
    {
        if (id == SelectedSubtitle) return;
        SelectedSubtitle = id;
        TracksChanged(subtitle: id ?? 0);
    }

    private void TracksChanged(int? audio = null, int? subtitle = null)
    {
        if (Item?.Part is { } part && server is { } on && !IsPrivate) savingTracks = on.SelectStreams(part.Id, audio, subtitle).Quietly();
        if (IsTranscoding) RestartStream().Go(); else Engine.Choose(AudioIndex(), SubtitleChoice());
    }

    private async Task RestartStream()
    {
        var (old, on, wasPaused, current) = (session, server, pauseRequested, Item?.Id);
        // The transcoder reads the choice from the server, so it has to be saved first.
        await savingTracks;
        if (closed || Item?.Id != current) return;
        StartStream();
        if (wasPaused) Pause();
        if (on != null) await on.StopTranscode(old);
    }

    // Recovering a lost stream

    /// <summary>A fresh stream from the server, from the same place.</summary>
    private void Reconnect()
    {
        if (server is not { } lost || Item == null || closed) return;
        if (recovery.Next(Time.Ticks) is not { } wait)
        {
            StopRecovery();
            Fail("The connection to your Plex server was lost, and it isn't answering.");
            return;
        }
        ErrorMessage = null;
        IsBuffering = true;
        pausedAt = null;
        streamLost = false;
        pauseRequested = false;
        stall.Reset();
        recovering = Job(recovering);
        TryAgain(lost.MachineID, wait, recovering.Token).Go();
    }

    private async Task TryAgain(string machineID, int wait, CancellationToken cancel)
    {
        await Time.Delay(wait, cancel);
        // Its address can have changed, on another network for example.
        var found = await app.FreshServer(machineID);
        cancel.ThrowIfCancellationRequested();
        if (found != null)
        {
            server = found;
            // The server answers but the file doesn't play: let Plex convert it.
            if (recovery.OpenedInVain()) forceTranscode = true;
            StartStream();
            await Time.Delay(30_000, cancel);
        }
        if (recovery.IsActive) Reconnect();
    }

    private void StopRecovery()
    {
        recovering?.Cancel();
        recovery.Stop();
    }

    /// <summary>The error card's button.</summary>
    public void Retry()
    {
        StopRecovery();
        Reconnect();
    }

    public bool CanRetry => Item != null;

    /// <summary>
    /// The computer was asleep: the stream is gone, but not your place. It waits for you to press play, rather than
    /// starting to talk in the dark.
    /// </summary>
    public void WokeFromSleep()
    {
        if (closed || Item == null || ErrorMessage != null) return;
        if (IsPlaying || recovery.IsActive || IsBuffering) Pause();
        streamLost = true;
    }

    // IEngineListener

    public void BufferingChanged(bool buffering)
    {
        // Asleep in the middle of loading: nothing is coming any more.
        if (!closed && !(buffering && streamLost)) IsBuffering = buffering;
    }

    public void DurationKnown(double seconds)
    {
        if (seconds > 0 && (Duration <= 0 || Math.Abs(seconds - Duration) > 2)) Duration = seconds;
    }

    public void VideoSizeChanged(int width, int height)
    {
        if (width > 0 && height > 0) VideoSize = (width, height);
    }

    public void Failed(string message, bool connection)
    {
        if (closed) return;
        // Lost while paused: Play() opens it again, rather than it starting up by itself.
        if (pauseRequested) streamLost = true;
        else if (recovery.IsActive || hasPlayed || connection) Reconnect();
        else if (!IsTranscoding)
        {
            forceTranscode = true;
            StartStream();
        }
        else Fail($"This video couldn't be played ({message}).");
    }

    public void Ended()
    {
        if (closed || recovery.IsActive) return;
        if (pauseRequested) streamLost = true;
        else if (Item != null && Rules.EndedEarly(CurrentTime, Duration, earlyEnd))
        {
            earlyEnd = CurrentTime;
            Reconnect();
        }
        else ItemEnded();
    }

    public void PlayingChanged(bool playing)
    {
        if (closed || playing == IsPlaying) return;
        IsPlaying = playing;
        pausedAt = playing ? null : Time.Ticks;
        Computer.KeepAwake(playing);
        if (playing)
        {
            PausedBySleepTimer = false;
            timerFade = FadeFor(SleepTimer.Remaining);
            ApplyVolume();
        }
        else EndStillWatching();
        UpdateBedtimeLook();
        // At the end it has already been reported as stopped.
        if (playing || Time.Ticks - endedAt > 500) Report(playing ? "playing" : "paused");
    }

    // Time

    /// <summary>Twice a second.</summary>
    public void Tick()
    {
        var now = Time.Ticks;
        var gap = now - lastTick;
        lastTick = now;
        if (closed) return;
        if (gap > Asleep) WokeFromSleep();
        if (IsPlaying) SleepTimer.Advance(Math.Min(gap, 5000) / 1000.0);
        if (IsScrubbing || recovery.IsActive && pauseRequested) return;
        var seconds = Engine.Position;
        if (IsPlaying && !IsBuffering && seconds > startedFrom + 0.3)
        {
            hasPlayed = true;
            if (recovery.IsActive)
            {
                recovering?.Cancel();
                recovery.Recovered(now);
            }
        }
        // A stream that has only just been lost says 0; your place is where it was.
        if (hasPlayed && !streamLost && !recovery.IsActive && Math.Abs(seconds - CurrentTime) > 0.05) CurrentTime = seconds;
        // The engine can also get stuck without knowing: it says it's playing, but the picture stands still.
        var stuck = seconds == lastPosition;
        lastPosition = seconds;
        if (stall.Update(IsPlaying && (IsBuffering || stuck) && !recovery.IsActive, now))
        {
            Reconnect();
            return;
        }
        UpdateMarker();
        if (!IsPlaying) return;
        if (now - lastReport > 10_000) Report("playing");
        WatchForSleep();
    }

    // Skip intro and credits

    private void UpdateMarker()
    {
        var marker = Item?.Markers.Find(m => CurrentTime >= m.Start && CurrentTime < m.End - 0.5);
        if (marker?.Id != ActiveMarker?.Id) ActiveMarker = marker;
        if (marker == null || !IsPlaying || autoSkipped.Contains(marker.Id)) return;
        var action = Rules.AutoSkipAction(
            marker, Prefs.Bool(Prefs.AutoSkipIntro), Prefs.Bool(Prefs.AutoSkipCredits), MarkerSkipsToNext,
            nextWouldPlay: Prefs.Bool(Prefs.Autoplay) || IsSleepMix || SleepTimer.Mode == SleepMode.EndOfItem);
        if (action == AutoSkip.None) return;
        autoSkipped.Add(marker.Id);
        if (action == AutoSkip.Skip)
        {
            SkipMarker();
            return;
        }
        ActiveMarker = null;
        Seek(marker.End);
    }

    /// <summary>True when skipping the credits should go straight to the next episode.</summary>
    private bool MarkerSkipsToNext =>
        ActiveMarker is { IsCredits: true } m && NextItem != null && SleepTimer is not { Mode: SleepMode.EndOfItem, ItemsLeft: 0 } && (m.IsFinal || m.End >= Duration - 3);

    public string? SkipMarkerLabel => ActiveMarker is not { } m ? null : MarkerSkipsToNext ? "Next Episode" : m.IsIntro ? "Skip Intro" : "Skip Credits";

    public void SkipMarker()
    {
        if (ActiveMarker is not { } marker) return;
        var toNext = MarkerSkipsToNext;
        ActiveMarker = null;
        if (toNext) ItemEnded(playNextNow: true); else Seek(marker.End);
    }

    // Reporting

    private void Report(string state)
    {
        if (server is not { } on || Item is not { } current || IsPrivate || current.RatingKey == quietKey) return;
        lastReport = Time.Ticks;
        on.ReportTimeline(current.RatingKey, state, (long)(CurrentTime * 1000), (long)(Duration * 1000), session).Go();
    }

    private void ItemEnded(bool playNextNow = false)
    {
        if (Time.Ticks - endedAt < 500) return;
        endedAt = Time.Ticks;
        if (Item is { } current && server is { } on)
        {
            CurrentTime = Duration;
            Report("stopped");
            if (!IsPrivate && current.RatingKey != quietKey) on.SetWatched(current.RatingKey, true).Quietly().Go();
        }
        if (SleepTimer.Mode == SleepMode.EndOfItem)
        {
            // "After N more episodes" keeps going even with autoplay off.
            if (SleepTimer.ItemEnded() || NextItem == null)
            {
                SleepTimer.Cancel();
                SleepTimerFired();
                return;
            }
        }
        else if (!playNextNow && !(Prefs.Bool(Prefs.Autoplay) || IsSleepMix) || NextItem == null) return;
        if (playNextNow) PlayNext(); else StartUpNext();
    }

    // Transport

    public void Play()
    {
        // Just woken from sleep: notice that first, or the next tick would pause it again.
        Tick();
        if (Duration > 0 && CurrentTime >= Duration - 1) Seek(0);
        // Back within five minutes: you weren't asleep after all.
        if (LastDoze is { } doze && PausedBySleepTimer && SleepJournal.Shared.Find(doze.Id)?.Answered == false && Time.Now - doze.Date < 5 * 60_000)
        {
            SleepJournal.Shared.Remove(doze.Id);
            LastDoze = null;
        }
        PausedBySleepTimer = false;
        quietKey = null;
        NoteActivity();
        if (!recovery.IsActive)
        {
            pauseRequested = false;
            if (ErrorMessage != null && Item != null) Retry();
            else if (streamLost || Time.Ticks - pausedAt > ReconnectAfterPause) Reconnect();
            else Engine.Play();
        }
        UpdateBedtimeLook();
    }

    public void Pause()
    {
        pauseRequested = true;
        pausedAt ??= Time.Ticks;
        if (recovery.IsActive)
        {
            // Stop trying; pressing play tries again.
            StopRecovery();
            streamLost = true;
        }
        if (streamLost) IsBuffering = false;
        Engine.Pause();
    }

    public void TogglePlayPause()
    {
        if (IsPlaying || recovery.IsActive) Pause(); else Play();
    }

    /// <summary>One more stretch: adds to a running timer, or after the timer paused playback, plays on with a fresh one.</summary>
    public void Snooze()
    {
        if (SleepTimer.Mode == SleepMode.Countdown) SleepTimer.Extend(SleepTimer.Snooze);
        else
        {
            SleepTimer.Start(SleepTimer.Snooze);
            if (!IsPlaying) Play();
        }
        Flash($"Sleep timer: {SleepTimer.Snooze} more minutes");
    }

    public void ToggleScreenDimmed()
    {
        IsScreenDimmed = !IsScreenDimmed;
        Flash(IsScreenDimmed ? "Screen dimmed. Press D, or click the sun, to bring the picture back." : "Picture back on");
    }

    public void Skip(int seconds) => Seek(CurrentTime + seconds);

    public void Seek(double seconds)
    {
        // Back to the ending, or to the start again: you're not done with this one.
        CancelUpNext();
        CurrentTime = Math.Clamp(seconds, 0, Duration > 1 ? Duration - 1 : Math.Max(seconds, 0));
        startedFrom = CurrentTime;
        Engine.Seek(CurrentTime);
        Report(IsPlaying ? "playing" : "paused");
    }

    public void ChooseSpeed(double value)
    {
        Speed = value;
        Engine.SetSpeed(value);
    }

    /// <summary>The next faster (1) or slower (-1) speed.</summary>
    public void ChangeSpeed(int step) => ChooseSpeed(Speeds[Math.Clamp(Array.IndexOf(Speeds, Speed) + step, 0, Speeds.Length - 1)]);

    public void SetVolume(double value)
    {
        Volume = Math.Clamp(value, 0, 1);
        IsMuted = false;
        Prefs.Set(Prefs.Volume, Volume * 100);
        ApplyVolume();
    }

    public void ChangeVolume(double by) => SetVolume(Volume + by);

    public void ToggleMute()
    {
        IsMuted = !IsMuted;
        ApplyVolume();
    }

    private void ApplyVolume() => Engine.SetVolume(IsMuted ? 0 : Volume * Math.Min(timerFade, idleFade));

    // Up next

    private async Task LoadNextItem(PlexItem current)
    {
        NextItem = null;
        if (server is not { } on) return;
        PlexItem? After(List<PlexItem> all) => all.FindIndex(i => i.RatingKey == current.RatingKey) is >= 0 and var at ? all.Skip(at + 1).FirstOrDefault(i => i.IsPlayable) : null;
        try
        {
            var found =
                IsSleepMix ? await NextMixEpisode(current.Id)
                : playlistKey != null ? After(await on.PlaylistItems(playlistKey))
                : current is { IsEpisode: true, GrandparentRatingKey: { } show } ? After(await on.AllLeaves(show))
                : null;
            if (Item?.Id == current.Id) NextItem = found;
        }
        catch (PlexException) { }
    }

    private void StartUpNext()
    {
        upNext = Job(upNext);
        CountDown(upNext.Token).Go();
    }

    private async Task CountDown(CancellationToken cancel)
    {
        for (var left = 10; left > 0; left--)
        {
            UpNextSecondsLeft = left;
            await Time.Delay(1000, cancel);
        }
        PlayNext();
    }

    public void CancelUpNext()
    {
        upNext?.Cancel();
        UpNextSecondsLeft = null;
    }

    public void PlayNext()
    {
        CancelUpNext();
        if (NextItem is { } next && (app.ServerById(next.ServerID) ?? server) is { } target) Advance(next, target, Item?.Id).Go();
    }

    private async Task Advance(PlexItem next, PlexServer target, string? current)
    {
        IsBuffering = true;
        try
        {
            var full = await target.Metadata(next.RatingKey);
            // Pressed twice: one step forward, not two.
            if (!closed && Item?.Id == current) Begin(full, IsSleepMix ? 0 : (full.ViewOffset ?? 0) / 1000.0, target);
        }
        catch (PlexException e) { Fail(e.Message); }
    }

    // Sleep timer

    private double FadeFor(double remaining) => SleepTimer.Mode != SleepMode.Countdown || !SleepTimer.FadesOut ? 1 : Math.Clamp(remaining / SleepTimer.FadeDuration, 0, 1);

    private void SleepTick(double remaining)
    {
        timerFade = FadeFor(remaining);
        ApplyVolume();
        UpdateBedtimeLook();
    }

    private void SleepTimerStarted()
    {
        bedtimeStart = Time.Now;
        if (!Prefs.Bool(Prefs.HideSubtitles) || SelectedSubtitle == null) return;
        SelectSubtitle(null);
        Flash("Subtitles off while you fall asleep");
    }

    private void SleepTimerFired()
    {
        var idle = Idle.Seconds;
        Pause();
        CancelUpNext();
        EndStillWatching();
        PausedBySleepTimer = true;
        timerFade = 1;
        ApplyVolume();
        Report("paused");
        if (idle >= 120) SleepStats.Shared.Note(bedtimeStart, Time.Now - (long)(idle * 1000));
        NoteDozedOff();
        if (Prefs.Bool(Prefs.BedtimeLook)) BedtimeLevel = 1;
        Computer.KeepAwake(false);
        FinishNight(SleepEndAction.Current).Go();
    }

    private async Task FinishNight(SleepEndAction action)
    {
        if (action == SleepEndAction.Pause) return;
        // Give the server a moment to record the position first.
        await Time.Delay(2000, life.Token);
        if (!PausedBySleepTimer) return;
        if (action == SleepEndAction.DisplayOff) Computer.TurnOffDisplay(); else Computer.Sleep();
    }

    // Bedtime: "Still watching?", dozing off, the bedtime look

    /// <summary>Input the idle time can't see, or "I'm still here".</summary>
    public void NoteActivity()
    {
        Idle.Note();
        NoteAwake();
        EndStillWatching();
    }

    private void NoteAwake()
    {
        if (Item == null) return;
        awakeItem = Item;
        awakePosition = CurrentTime;
        startedWhileIdle.Clear();
    }

    private void WatchForSleep()
    {
        var idle = Idle.Seconds;
        if (idle < 3) NoteAwake();
        if (stillWatchingDeadline is { } deadline)
        {
            if (idle < 1.5) EndStillWatching();
            else
            {
                var left = (deadline - Time.Ticks) / 1000.0;
                StillWatchingLeft = Math.Max(0, (int)Math.Ceiling(left));
                idleFade = SleepTimer.FadesOut ? Math.Clamp(left / StillWatching.Grace, 0, 1) : 1;
                ApplyVolume();
                if (left <= 0)
                {
                    SleepTimerFired();
                    return;
                }
            }
        }
        else if (StillWatching.Minutes is > 0 and var minutes && idle >= minutes * 60)
        {
            stillWatchingDeadline = Time.Ticks + (long)(StillWatching.Grace * 1000);
            StillWatchingLeft = (int)StillWatching.Grace;
        }
        UpdateBedtimeLook();
    }

    private void EndStillWatching()
    {
        if (stillWatchingDeadline == null) return;
        stillWatchingDeadline = null;
        StillWatchingLeft = null;
        idleFade = 1;
        ApplyVolume();
        UpdateBedtimeLook();
    }

    /// <summary>After playback stopped with nobody around: remembers where you were last awake, and what played after.</summary>
    private void NoteDozedOff()
    {
        if (awakeItem is not { } awake || IsPrivate || Idle.Seconds < 120) return;
        var current = Item;
        var slept = startedWhileIdle.Where(i => i.Id != awake.Id).ToList();
        var record = new DozeRecord($"{Time.Now}", Time.Now, new JournalItem(awake), awakePosition, awake.Id != current?.Id, [.. slept.Select(i => new JournalItem(i))]);
        SleepJournal.Shared.Add(record);
        LastDoze = record;
        if (slept.Any(i => i.Id == current?.Id)) quietKey = current?.RatingKey;
        if (SleptThroughMode.Current != SleptThroughMode.KeepUnwatched) return;
        if (awake.Id == current?.Id) Seek(awakePosition);
        KeepUnwatchedSoon(record).Go();
    }

    private async Task KeepUnwatchedSoon(DozeRecord record)
    {
        // The server records the last position first.
        await Time.Delay(3000);
        await SleepJournal.Shared.KeepUnwatched(record, app.ServerById);
    }

    /// <summary>"Back to where you dozed off", on the sleep timer's card.</summary>
    public void ReturnToDoze()
    {
        if (LastDoze is not { } doze) return;
        LastDoze = null;
        if (doze.Item.Id == Item?.Id)
        {
            SleepJournal.Shared.Remove(doze.Id);
            Seek(doze.Position);
            Play();
            return;
        }
        if (app.ServerById(doze.Item.ServerID) is not { } target) return;
        PausedBySleepTimer = false;
        NoteActivity();
        IsBuffering = true;
        GoBack(doze, target).Go();
    }

    private async Task GoBack(DozeRecord doze, PlexServer target)
    {
        if (SleepJournal.Shared.Find(doze.Id)?.NeedsAnswer == true) await SleepJournal.Shared.KeepUnwatched(doze, app.ServerById);
        SleepJournal.Shared.Remove(doze.Id);
        if (!closed) await Open(target, doze.Item.RatingKey, _ => doze.Position);
    }

    /// <summary>Dims the picture and warms it as the sleep timer runs out.</summary>
    private void UpdateBedtimeLook()
    {
        if (PausedBySleepTimer) return;
        var level = 0.0;
        if (Prefs.Bool(Prefs.BedtimeLook))
        {
            if (SleepTimer.Mode == SleepMode.Countdown) level = 1 - SleepTimer.Remaining / Math.Min(600, (SleepTimer.ChosenMinutes ?? 10) * 60.0);
            else if (SleepTimer is { Mode: SleepMode.EndOfItem, ItemsLeft: 0 } && Duration > 0) level = 1 - (Duration - CurrentTime) / Math.Min(600, Duration);
            if (StillWatchingLeft is { } left) level = Math.Max(level, 1 - left / StillWatching.Grace);
        }
        var value = Math.Clamp(level, 0, 1);
        if (Math.Abs(value - BedtimeLevel) > 0.003 || value == 0) BedtimeLevel = value;
    }

    // Sleep Mix

    private async Task StartSleepMix()
    {
        if (shuffled == null && SleepMix.Shared.Shows.Count == 0)
        {
            Fail("Your Sleep Mix is empty. Pick a few comfort shows under Sleep Mix first.");
            return;
        }
        if (await NextMixEpisode(null) is { } pick && app.ServerFor(pick) is { } target) await Open(target, pick.RatingKey, _ => 0);
        else Fail("Couldn't reach the servers your Sleep Mix shows are on.");
    }

    /// <summary>A random episode of a random Sleep Mix show, avoiding ones played recently.</summary>
    private async Task<PlexItem?> NextMixEpisode(string? current)
    {
        MixShow[] shows = shuffled != null ? [shuffled] : [.. SleepMix.Shared.Shows];
        Random.Shared.Shuffle(shows);
        foreach (var show in shows)
        {
            if (app.ServerById(show.ServerID) is not { } on) continue;
            if (!mixEpisodes.TryGetValue(show.Id, out var episodes))
            {
                if (await on.AllLeaves(show.RatingKey).OrNull() is not { } found) continue;
                mixEpisodes[show.Id] = episodes = found;
            }
            var pool = SleepMix.Pool(episodes, current, mixRecent, SleepMix.Shared.Blocked, Prefs.Bool(Prefs.MixWatchedOnly));
            if (pool.Count == 0) continue;
            var pick = pool[Random.Shared.Next(pool.Count)];
            mixRecent.Enqueue(pick.Id);
            if (mixRecent.Count > 40) mixRecent.Dequeue();
            return pick;
        }
        return null;
    }

    /// <summary>Keeps this episode out of the Sleep Mix for good, and moves on to another.</summary>
    public async Task NeverPlayInMix()
    {
        if (Item is not { } current || !IsSleepMix) return;
        SleepMix.Shared.Block(current);
        Flash("The Sleep Mix won't play this episode again.");
        if (NextItem == null)
        {
            var next = await NextMixEpisode(current.Id);
            if (closed || Item?.Id != current.Id) return;
            NextItem = next;
        }
        PlayNext();
    }

    // Private viewing and messages

    public void TogglePrivate()
    {
        if (IsSleepMix) return;
        IsPrivate = !IsPrivate;
        if (!IsPrivate) Report(IsPlaying ? "playing" : "paused");
        Flash(IsPrivate ? "Private: this won't change your watch history" : "Private viewing is off");
    }

    public void Flash(string message)
    {
        if (closed) return;
        Toast = message;
        toasting = Job(toasting);
        HideToast(message.Length > 50 ? 6000 : 3000, toasting.Token).Go();
    }

    private async Task HideToast(int after, CancellationToken cancel)
    {
        await Time.Delay(after, cancel);
        Toast = null;
    }

    // Ending

    private void FinishSession()
    {
        if (Item != null) Report("stopped");
        if (IsTranscoding && server is { } on) on.StopTranscode(session).Go();
        CancelUpNext();
    }

    public void Close()
    {
        if (closed) return;
        FinishSession();
        closed = true;
        life.Cancel();
        Computer.KeepAwake(false);
        Engine.Release();
    }
}
