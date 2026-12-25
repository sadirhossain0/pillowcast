namespace Pillowcast;

public enum SleepMode { Off, Countdown, EndOfItem }

/// <summary>What happens when the sleep timer ends.</summary>
public record SleepEndAction(string Key, string Title)
{
    public static readonly SleepEndAction Pause = new("pause", "Just pause");
    public static readonly SleepEndAction DisplayOff = new("displayOff", "Pause and turn off the screen");
    public static readonly SleepEndAction SleepComputer = new("sleepDevice", "Pause and put the computer to sleep");
    public static readonly SleepEndAction[] All = [Pause, DisplayOff, SleepComputer];
    public static SleepEndAction Current => All.FirstOrDefault(a => a.Key == Prefs.String(Prefs.SleepAction)) ?? Pause;
}

/// <summary>Counts down only while the video plays. The last <see cref="FadeDuration"/> fades the sound; then <see cref="OnFire"/>.</summary>
public sealed class SleepTimer : Model
{
    public static readonly int[] Presets = [15, 30, 45, 60, 90, 120];
    public static readonly int[] FadeChoices = [1, 3, 5, 10];

    /// <summary>What "snooze" adds: the +15 button, and the card after the timer paused playback.</summary>
    public const int Snooze = 15;

    /// <summary>Seconds before the end that the sound fades.</summary>
    public static double FadeDuration => Math.Max(1, Prefs.Int(Prefs.SleepFadeMinutes)) * 60.0;

    public SleepMode Mode { get => Get(field); private set => Set(ref field, value); }
    public double Remaining { get => Get(field); private set => Set(ref field, value); }
    public int? ChosenMinutes { get => Get(field); private set => Set(ref field, value); }
    /// <summary>"After N more episodes": how many still play after the current video.</summary>
    public int ItemsLeft { get => Get(field); private set => Set(ref field, value); }

    public Action<double> OnTick = _ => { };
    public Action OnFire = () => { };
    /// <summary>A countdown or "stop after" was just set.</summary>
    public Action OnStart = () => { };

    public bool IsActive => Mode != SleepMode.Off;
    public bool FadesOut => Prefs.Bool(Prefs.SleepFade);
    public bool IsFading => Mode == SleepMode.Countdown && Remaining <= FadeDuration;

    public string ShortLabel => Mode switch
    {
        SleepMode.Off => "",
        SleepMode.EndOfItem => ItemsLeft == 0 ? "End" : $"+{ItemsLeft}",
        _ => Text.Time(Math.Ceiling(Remaining)),
    };

    public string EndOfItemLabel => ItemsLeft == 0 ? "Sleeping after this video" : $"Stopping after {Text.Plural(ItemsLeft, "more episode")}";

    public void Start(int minutes)
    {
        Mode = SleepMode.Countdown;
        ChosenMinutes = minutes;
        ItemsLeft = 0;
        Remaining = minutes * 60.0;
        OnTick(Remaining);
        OnStart();
    }

    public void StartEndOfItem(int more = 0)
    {
        Clear(SleepMode.EndOfItem);
        ItemsLeft = Math.Max(0, more);
        OnStart();
    }

    public void Extend(int minutes)
    {
        if (Mode != SleepMode.Countdown)
        {
            Start(minutes);
            return;
        }
        Remaining += minutes * 60;
        OnTick(Remaining);
    }

    public void Cancel() => Clear(SleepMode.Off);

    private void Clear(SleepMode to)
    {
        Mode = to;
        ChosenMinutes = null;
        ItemsLeft = 0;
        Remaining = 0;
        OnTick(double.PositiveInfinity);
    }

    /// <summary>A video ended. True when playback should stop here rather than go on to the next one.</summary>
    public bool ItemEnded()
    {
        if (Mode != SleepMode.EndOfItem) return false;
        if (ItemsLeft > 0)
        {
            ItemsLeft--;
            return false;
        }
        Cancel();
        return true;
    }

    /// <summary>One step of the countdown, while a video plays.</summary>
    public void Advance(double seconds)
    {
        if (Mode != SleepMode.Countdown) return;
        Remaining = Math.Max(0, Remaining - seconds);
        OnTick(Remaining);
        if (Remaining > 0) return;
        Mode = SleepMode.Off;
        ChosenMinutes = null;
        OnFire();
    }
}
