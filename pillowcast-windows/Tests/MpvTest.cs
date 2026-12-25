using System.Diagnostics;

namespace Pillowcast.Tests;

/// <summary>The real mpv playing the real clip, without a screen or speakers.</summary>
public class MpvTest : PlexTest, IEngineListener
{
    private readonly MpvEngine mpv;
    private readonly List<string> said = [];
    private bool playing, buffering = true;
    private double length;

    public MpvTest() => mpv = NewMpv(this);

    private MpvEngine NewMpv(IEngineListener? listener) => new(Folder, ("vo", "null"), ("ao", "null"), ("hwdec", "no")) { Listener = listener };

    public override void Dispose()
    {
        mpv.Release();
        base.Dispose();
    }

    void IEngineListener.PlayingChanged(bool on) => playing = on;
    void IEngineListener.BufferingChanged(bool on) => buffering = on;
    void IEngineListener.DurationKnown(double seconds) => length = seconds;
    void IEngineListener.VideoSizeChanged(int width, int height) => said.Add($"{width}x{height}");
    void IEngineListener.Ended() => said.Add("ended");
    void IEngineListener.Failed(string message, bool connection) => said.Add($"failed {connection}");

    protected override string Describe() => $"position {mpv.Position}, playing {playing}, buffering {buffering}, said {string.Join(" | ", said)}";

    /// <summary>mpv has its own clock.</summary>
    private void Soon(string what, Func<bool> done)
    {
        var real = Stopwatch.StartNew();
        while (!done() && real.Elapsed.TotalSeconds < 15)
        {
            Pump.Run();
            Thread.Sleep(5);
        }
        if (!done()) Assert.Fail($"Timed out waiting for {what}.\n{Describe()}");
    }

    private Stream Clip(double start = 0, string token = FakePlex.Account) =>
        new($"{Fake.Base}/library/parts/1000/file.mp4", new() { ["X-Plex-Token"] = token, ["X-Test"] = "a, b" }, start, 0, new Subtitle.Off());

    [Fact]
    public void PlaysSeeksPausesAndEnds()
    {
        mpv.Open(Clip(12));
        Assert.True(playing && buffering);
        Assert.Equal(12, mpv.Position);
        Soon("playing", () => !buffering && mpv.Position > 12.3);
        Assert.InRange(length, 39, 41);
        Assert.Contains("160x90", said);
        mpv.Pause();
        Soon("the pause", () => !playing);
        var at = mpv.Position;
        Thread.Sleep(300);
        Assert.InRange(mpv.Position, at, at + 0.2);
        mpv.Seek(20);
        Soon("the new place", () => !buffering);
        Assert.InRange(mpv.Position, 19.5, 20.5);
        mpv.Play();
        Assert.True(playing);
        mpv.Pause();
        Assert.False(playing);
        mpv.Play();
        Soon("playing on", () => playing && mpv.Position > 20.3);
        mpv.Choose(0, new Subtitle.File($"{Fake.Base}/library/streams/3?X-Plex-Token={FakePlex.Account}"));
        Soon("the subtitles", () => Fake.Count("/library/streams/3") > 0);
        mpv.SetSpeed(2);
        mpv.SetBedtimeLevel(0.5);
        mpv.Seek(39);
        Soon("the end", () => said.Contains("ended"));
        Assert.DoesNotContain(said, s => s.StartsWith("failed"));
    }

    [Fact]
    public void GoesBackAfterTheEnd()
    {
        void ToTheEnd()
        {
            said.Clear();
            Soon("playing", () => !buffering);
            mpv.Seek(39.5);
            Soon("the end", () => said.Contains("ended") && !playing);
        }
        mpv.Open(Clip());
        ToTheEnd();
        mpv.Seek(5);
        Soon("playing on from there", () => playing && !buffering && mpv.Position is > 5.2 and < 20);
        ToTheEnd();
        // The sleep timer: back to where you dozed off, without starting to talk.
        mpv.Pause();
        mpv.Seek(5);
        Soon("the picture", () => !buffering);
        Thread.Sleep(300);
        Assert.False(playing);
        Assert.InRange(mpv.Position, 4.7, 5.3);
        mpv.Play();
        Soon("playing", () => playing && mpv.Position > 5.3);
    }

    [Fact]
    public void AnotherStreamReplacesTheOneThatsPlaying()
    {
        mpv.Open(Clip());
        Soon("playing", () => mpv.Position > 0.3);
        mpv.Open(Clip(30));
        Soon("the other one", () => !buffering && mpv.Position > 30.2);
        Assert.DoesNotContain("ended", said);
        // And straight after each other, before the first has loaded.
        mpv.Open(Clip(5));
        mpv.Open(Clip(10));
        Soon("the last one", () => !buffering && mpv.Position is > 10.2 and < 13);
        Assert.DoesNotContain("ended", said);
    }

    [Fact]
    public void SaysWhenTheServerRefuses()
    {
        mpv.Open(Clip(token: "wrong"));
        Soon("the failure", () => said.Contains("failed True"));
        Assert.False(playing);
        Assert.False(buffering);
    }

    [Fact]
    public void ItDrivesTheWholePlayer()
    {
        Time.Provider = TimeProvider.System;
        SignInForReal();
        var app = new AppModel(Secrets, () => NewMpv(null), Opened.Add);
        app.Bootstrap().Go();
        Soon("signing in", () => app.Phase == Phase.Ready);
        app.Play(new PlayRequest("211"));
        var player = app.Player!;
        Soon("the intro skipped", () => player.CurrentTime > 8 && player is { IsPlaying: true, IsBuffering: false });
        Soon("the next episode known", () => player.NextItem != null);
        player.Seek(34.5);
        Soon("the next episode where you left it", () => player.Item?.RatingKey == "212" && player.CurrentTime > 12.5);
        Assert.Null(player.ErrorMessage);
        app.ClosePlayer();
        Soon("the last report", () => Fake.Timelines.Any(t => t["state"] == "stopped" && t["ratingKey"] == "212"));
    }

    private void SignInForReal()
    {
        App.SignIn().Go();
        Soon("signing in", () => App.Phase == Phase.Ready);
    }
}
