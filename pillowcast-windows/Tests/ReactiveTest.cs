namespace Pillowcast.Tests;

public class ReactiveTest : AppTest
{
    private readonly State<int> a = new(1), b = new(10);

    [Fact]
    public void RunsAgainOnlyForWhatItRead()
    {
        List<int> seen = [];
        using var effect = new Effect(() => seen.Add(a.Value > 1 ? b.Value : 0));
        b.Value = 11;
        Pump.Run();
        Assert.Equal([0], seen);
        a.Value = 2;
        a.Value = 3; // Twice before anything is drawn: once is enough.
        Pump.Run();
        Assert.Equal([0, 11], seen);
        b.Value = 12;
        Pump.Run();
        a.Value = 3;
        Pump.Run();
        Assert.Equal([0, 11, 12], seen);
        effect.Dispose();
        b.Value = 13;
        Pump.Run();
        Assert.Equal(3, seen.Count);
    }

    [Fact]
    public void InnerEffectsEndWithTheirOwner()
    {
        List<string> log = [];
        using var outer = new Effect(() =>
        {
            var n = a.Value;
            Effect.OnCleanup(() => log.Add($"end {n}"));
            _ = new Effect(() => log.Add($"{n}/{b.Value}"));
            Effect.Untracked(() => b.Value);
        });
        b.Value = 11;
        Pump.Run();
        (a.Value, b.Value) = (2, 12); // The inner one of before must not run any more.
        Pump.Run();
        Assert.Equal(["1/10", "1/11", "end 1", "2/12"], log);
        outer.Dispose();
        b.Value = 13;
        Pump.Run();
        Assert.Equal("end 2", log[^1]);
    }

    [Fact]
    public void SettingsCanBeWatched()
    {
        List<bool> seen = [];
        using var effect = new Effect(() => seen.Add(Prefs.Bool(Prefs.Autoplay)));
        Prefs.Set(Prefs.Autoplay, false);
        Prefs.Set(Prefs.Look, "ember");
        Pump.Run();
        Assert.Equal([true, false], seen);
    }
}
