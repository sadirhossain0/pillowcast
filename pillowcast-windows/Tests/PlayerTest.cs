namespace Pillowcast.Tests;

/// <summary>The player's behaviour, with a stand-in for the video itself.</summary>
public class PlayerTest : PlexTest
{
    public PlayerTest() => SignIn();

    private void Play(string key, Func<PlayRequest, PlayRequest>? change = null)
    {
        var request = new PlayRequest(key);
        App.Play(change?.Invoke(request) ?? request);
        Until($"{key} playing", () => Player.Item?.RatingKey == key && Player is { IsPlaying: true, IsBuffering: false });
    }

    private string[] States(string key) => [.. Fake.Timelines.Where(t => t["ratingKey"] == key).Select(t => t["state"])];
    private void NextIsKnown() => Until("the next episode known", () => Player.NextItem != null);

    [Fact]
    public void ClosingTheAppStillTellsPlexThatItStopped()
    {
        Play("212");
        Player.Close();
        Http.Finish(10_000);
        Assert.Contains(Fake.Timelines, t => t["ratingKey"] == "212" && t["state"] == "stopped");
    }

    [Fact]
    public void ResumesWhereYouLeftOffAndTellsPlex()
    {
        Play("212");
        var stream = Assert.Single(Engine.Opened);
        Assert.Equal(12, stream.Start);
        Assert.Contains("/library/parts/2120/file.mp4", stream.Url);
        Until("a position report", () => States("212").Contains("playing"));
        Pass(5000);
        Assert.InRange(Player.CurrentTime, 16, 18.5);
        Player.Pause();
        Until("the pause", () => States("212").Contains("paused"));
        Assert.False(Player.IsPlaying);
        App.ClosePlayer();
        Until("the end", () => States("212").Contains("stopped"));
        Assert.True(Engine.Released);
    }

    [Fact]
    public void PrivateViewingLeavesNoTrace()
    {
        Play("212", r => r with { IsPrivate = true });
        Pass(15_000);
        Player.Pause();
        App.ClosePlayer();
        Pass(2000);
        Thread.Sleep(100);
        Assert.Empty(Fake.Timelines);
        Assert.Empty(Fake.Scrobbled);
    }

    [Fact]
    public void SkipsTheIntroThenTheCreditsIntoTheNextEpisode()
    {
        Play("211");
        Until("the intro skipped", () => Player.CurrentTime > 8);
        NextIsKnown();
        // Going back over it on purpose doesn't jump out again.
        Player.Seek(3);
        Pass(1500);
        Assert.True(Player.CurrentTime < 6);
        Assert.Equal("Skip Intro", Player.SkipMarkerLabel);
        Player.Seek(34.5);
        Until("episode 2", () => Player.Item?.RatingKey == "212");
        Until("episode 1 watched", () => Fake.Scrobbled is ["211"]);
    }

    [Fact]
    public void WithoutAutoplayTheCreditsAreSkippedButNothingMorePlays()
    {
        Prefs.Set(Prefs.Autoplay, false);
        Play("211", r => r with { StartAt = 33 });
        NextIsKnown();
        Pass(3000);
        Engine.End();
        Pass(15_000);
        Assert.Equal("211", Player.Item?.RatingKey);
        Assert.Null(Player.UpNextSecondsLeft);
    }

    [Fact]
    public void CountsDownToTheNextEpisode()
    {
        Play("212", r => r with { StartAt = 36 });
        NextIsKnown();
        Engine.End();
        Until("the countdown", () => Player.UpNextSecondsLeft != null);
        // Back for another look at the ending.
        Player.Skip(-10);
        Assert.Null(Player.UpNextSecondsLeft);
        Pass(5000);
        Engine.End();
        Until("the countdown again", () => Player.UpNextSecondsLeft != null);
        Player.CancelUpNext();
        Pass(12_000);
        Assert.Equal("212", Player.Item?.RatingKey);
        Player.PlayNext();
        Player.PlayNext(); // Pressed twice: one step, not two.
        Until("episode 3", () => Player.Item?.RatingKey == "213" && Player.IsPlaying);
        Assert.True(Player.CurrentTime < 5);
    }

    [Fact]
    public void AfterALongPausePlayOpensAFreshStreamAtTheSamePlace()
    {
        Play("212");
        Player.Pause();
        Pass(30_000);
        Player.Play();
        Assert.Single(Engine.Opened); // A short pause plays on.
        Pass(1000);
        var place = Player.CurrentTime;
        Player.Pause();
        Pass(10 * 60_000);
        Player.Play();
        Until("a new stream", () => Engine.Opened.Count == 2 && Player.IsPlaying);
        Assert.InRange(Engine.Opened[1].Start, place - 0.7, place + 0.7);
        Until("playing on", () => Player.CurrentTime > place + 1);
        Assert.Null(Player.ErrorMessage);
    }

    [Fact]
    public void AfterTheComputerSleptItWaitsForYouAndThenPlaysOn()
    {
        Play("212");
        Pass(3000);
        var place = Player.CurrentTime;
        Clock.Advance(TimeSpan.FromHours(8)); // Nothing runs meanwhile.
        Pump.Run();
        Assert.False(Player.IsPlaying);
        Assert.False(Player.IsBuffering);
        Assert.InRange(Player.CurrentTime, place, place + 1);
        Pass(5000);
        Assert.Single(Engine.Opened);
        Player.Play();
        Until("a new stream", () => Engine.Opened.Count == 2 && Player.IsPlaying);
        Assert.InRange(Engine.Opened[1].Start, place - 1, place + 1);
    }

    [Fact]
    public void PlayPressedTheMomentTheComputerWakesIsntUndone()
    {
        Play("212");
        Player.Pause();
        Clock.Advance(TimeSpan.FromHours(8)); // Nothing runs meanwhile.
        Player.Play();
        Until("a new stream", () => Engine.Opened.Count == 2 && Player.IsPlaying);
        Pass(2000);
        Assert.True(Player.IsPlaying);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AStreamThatStopsArrivingIsOpenedAgain(bool silently)
    {
        Play("212");
        Pass(3000);
        Engine.Stall(silently);
        Until("a new stream", () => Engine.Opened.Count == 2);
        Until("playing on", () => !Player.IsBuffering && Player.CurrentTime > 15);
    }

    [Fact]
    public void KeepsTryingWhileTheServerSleepsAndPlaysOnceItsBack()
    {
        Play("212");
        Pass(3000);
        Fake.Asleep = true;
        Engine.Stall();
        Until("a server that's gone", () => App.OfflineServers.Count > 0);
        Pass(60_000);
        Assert.Null(Player.ErrorMessage);
        Fake.Asleep = false;
        Until("playing on", () => Engine.Opened.Count == 2 && Player.CurrentTime > 15.5, step: 250);
        Assert.False(Player.IsTranscoding); // The file was never the problem.
    }

    [Fact]
    public void GivesUpInTheEndAndTryAgainWorks()
    {
        Play("212");
        Pass(3000);
        Fake.Asleep = true;
        Engine.Stall();
        Until("an error message", () => Player.ErrorMessage != null, step: 250);
        Assert.False(Player.IsBuffering);
        Fake.Asleep = false;
        Player.Retry();
        Until("playing again", () => Player is { IsPlaying: true, IsBuffering: false, ErrorMessage: null } && Engine.Opened.Count == 2);
    }

    [Fact]
    public void AStreamLostWhilePausedWaitsForYou()
    {
        Play("212");
        Pass(3000);
        Player.Pause();
        Player.Failed("network connection failed", connection: true);
        Pass(5000);
        Assert.Single(Engine.Opened);
        Assert.Null(Player.ErrorMessage);
        Player.Play();
        Until("a new stream", () => Engine.Opened.Count == 2 && Player.IsPlaying);
    }

    [Fact]
    public void AFileThatDoesntPlayGoesThroughPlexsConverter()
    {
        Play("212");
        Player.Failed("no decoder", connection: false);
        Until("a converted stream", () => Engine.Opened.Count == 2);
        Assert.Contains("/video/:/transcode/universal/", Engine.Opened[1].Url);
        Assert.True(Player.IsTranscoding);
    }

    [Fact]
    public void TheSleepTimerFadesTheSoundDimsThePictureAndStops()
    {
        Prefs.Set(Prefs.SleepAction, "displayOff");
        var screenOff = 0;
        Computer.TurnOffDisplay = () => screenOff++;
        Play("212", r => r with { StartAt = 0, Sleep = new SleepCommand.Minutes(1) });
        Pass(20_000);
        Assert.InRange(Engine.Volume, 0.05, 0.4);
        Assert.True(Player.BedtimeLevel > 0.2 && Engine.Bedtime == Player.BedtimeLevel);
        Assert.True(Player.SleepTimer.IsFading);
        Player.Pause();
        var left = Player.SleepTimer.Remaining;
        Pass(60_000);
        Assert.InRange(Player.SleepTimer.Remaining, left - 0.6, left); // Only counts down while playing.
        Player.Seek(0);
        Player.Play();
        Until("the end of the timer", () => Player.PausedBySleepTimer);
        Assert.False(Engine.Playing);
        Assert.Equal(1, Engine.Volume); // The sound is back for next time.
        Assert.Equal(0, screenOff);
        Pass(2100);
        Assert.Equal(1, screenOff);
        Player.Snooze();
        Until("playing on", () => Player.IsPlaying);
        Assert.InRange(Player.SleepTimer.Remaining, 895, 900);
    }

    [Fact]
    public void StopsWhenThisVideoEnds()
    {
        Play("212", r => r with { StartAt = 36, Sleep = new SleepCommand.AfterEpisodes(0) });
        NextIsKnown();
        Engine.End();
        Pass(15_000);
        Assert.Equal("212", Player.Item?.RatingKey);
        Assert.True(Player.PausedBySleepTimer);
        Assert.Null(Player.UpNextSecondsLeft);
    }

    /// <summary>Hours of video with nobody around, until it asks.</summary>
    private void UntilAsked()
    {
        for (var i = 0; i < 200 && Player.StillWatchingLeft == null; i++)
        {
            Engine.Seek(5);
            Pass(10_000);
        }
        Assert.NotNull(Player.StillWatchingLeft);
    }

    [Fact]
    public void AsksWhetherYoureStillWatchingAndRemembersWhereYouDozedOff()
    {
        Prefs.Set(Prefs.StillWatching, 30);
        Play("212", r => r with { StartAt = 36 });
        // Asleep from here: the next episodes play by themselves.
        var place = Player.CurrentTime;
        NextIsKnown();
        Engine.End();
        Until("episode 3 by itself", () => Player.Item?.RatingKey == "213" && Player.IsPlaying);
        UntilAsked();
        for (var i = 0; i < 12; i++)
        {
            Engine.Seek(5);
            Pass(10_000);
        }
        Assert.True(Player.PausedBySleepTimer);
        var doze = Assert.Single(SleepJournal.Shared.Records);
        Assert.Equal("212", doze.Item.RatingKey);
        Assert.InRange(doze.Position, place - 4, place + 4);
        Assert.True(doze.ItemFinished && doze.NeedsAnswer);
        Assert.Equal("213", Assert.Single(doze.SleptThrough).RatingKey);

        Player.ReturnToDoze();
        Until("episode 2 where you dozed off", () => Player.Item?.RatingKey == "212" && Player.IsPlaying);
        Assert.InRange(Engine.Opened[^1].Start, doze.Position - 0.5, doze.Position + 0.5);
        Until("both unwatched again", () => Fake.Unscrobbled.Contains("212") && Fake.Unscrobbled.Contains("213"));
        Assert.Empty(SleepJournal.Shared.Records);
    }

    [Fact]
    public void ATouchAnswersStillWatching()
    {
        Prefs.Set(Prefs.StillWatching, 30);
        Play("212");
        UntilAsked();
        Idle.Note();
        Pass(1000);
        Assert.Null(Player.StillWatchingLeft);
        Assert.True(Player.IsPlaying);
        Assert.Equal(1, Engine.Volume);
    }

    [Fact]
    public void SubtitlesSoundAndQuality()
    {
        Play("212");
        Assert.Equal((0, new Subtitle.Off()), (Engine.Opened[0].Audio, Engine.Opened[0].Subtitle));
        Player.SelectSubtitle(3);
        Assert.Contains("/library/streams/3", Assert.IsType<Subtitle.File>(Engine.Chosen?.Subtitle).Url);
        Until("the choice saved", () => Fake.Count("PUT /library/parts/2120") == 1);
        // Subtitles go away when a sleep timer starts, if you want that.
        Prefs.Set(Prefs.HideSubtitles, true);
        Player.SleepTimer.Start(30);
        Assert.Null(Player.SelectedSubtitle);
        Prefs.Set(Prefs.Quality, StreamQuality.All[^1].Key);
        Play("100");
        Assert.Contains("/video/:/transcode/universal/", Engine.Opened[0].Url);
    }

    [Fact]
    public void TheVolumeIsRememberedAndMuteIsNot()
    {
        Play("212");
        Player.ChangeVolume(-0.4);
        Assert.Equal(0.6, Engine.Volume, 5);
        Player.ToggleMute();
        Assert.Equal(0, Engine.Volume);
        Play("100");
        Assert.Equal(0.6, Engine.Volume, 5);
        Player.ToggleMute();
        Player.ChangeVolume(0.1); // Turning it up is a way to hear it again.
        Assert.Equal(0.7, Engine.Volume, 5);
    }

    [Fact]
    public void TheSleepMixPlaysPrivatelyOneAfterAnother()
    {
        App.Play(PlayRequest.Mix(30));
        Until("a message about the empty mix", () => Player.ErrorMessage != null);
        SleepMix.Shared.Toggle(new PlexItem { RatingKey = "200", Type = "show", Title = "Lane", ServerID = FakePlex.Machine });
        App.Play(PlayRequest.Mix(30));
        Until("an episode", () => Player is { IsPlaying: true, NextItem: not null });
        Assert.True(Player.IsPrivate && Player.IsSleepMix);
        Assert.Equal(30, Player.SleepTimer.ChosenMinutes);
        var first = Player.Item!;
        Assert.Equal(0, Engine.Opened[0].Start);
        Player.NeverPlayInMix().Go();
        Until("another one", () => Player.Item?.Id != first.Id && Player.IsPlaying);
        Assert.Equal([first.Id], SleepMix.Shared.Blocked);
        Assert.Empty(Fake.Timelines);
    }
}
