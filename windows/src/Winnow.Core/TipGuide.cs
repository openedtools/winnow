namespace Winnow.Core;

/// <summary>The three first-run tips, each shown when it is useful rather than as a tour up front:
/// label the ones you like → see only those (F) → copy them off the card. Same rules as the Mac app
/// (TipGuide.swift); both test suites run Tests/SharedFixtures/tips.json.</summary>
public enum Tip { Label, Filter, Copy }

/// <summary>Where someone is in the tips. Stored as a number in settings.json, so it survives quitting.</summary>
public enum TipStep { Label = 0, Filter = 1, Copy = 2, Done = 3 }

public enum TipEventKind { Labeled, ShowedLabeledOnly, Copied, GotIt, Skip, ShowAgain }

/// <summary>Something that happened that the tips care about. <see cref="Total"/> is how many photos now have a
/// label, for <see cref="TipEventKind.Labeled"/>.</summary>
public readonly record struct TipEvent(TipEventKind Kind, int Total = 0)
{
    public static TipEvent Labeled(int total) => new(TipEventKind.Labeled, total);
    public static readonly TipEvent ShowedLabeledOnly = new(TipEventKind.ShowedLabeledOnly);
    public static readonly TipEvent Copied = new(TipEventKind.Copied);
    public static readonly TipEvent GotIt = new(TipEventKind.GotIt);
    public static readonly TipEvent Skip = new(TipEventKind.Skip);
    public static readonly TipEvent ShowAgain = new(TipEventKind.ShowAgain);
}

public static class TipRules
{
    /// <summary>Labeling this many photos counts as having learned the first tip.</summary>
    public const int LabelsToLearn = 3;

    public static TipStep Next(TipStep step, TipEvent e) => e.Kind switch
    {
        TipEventKind.Skip => TipStep.Done,
        TipEventKind.ShowAgain => TipStep.Label,
        TipEventKind.Copied => TipStep.Done,
        TipEventKind.GotIt => step >= TipStep.Copy ? TipStep.Done : step + 1,
        TipEventKind.Labeled => step == TipStep.Label && e.Total >= LabelsToLearn ? TipStep.Filter : step,
        TipEventKind.ShowedLabeledOnly => step is TipStep.Label or TipStep.Filter ? TipStep.Copy : step,
        _ => step,
    };

    /// <summary>The tip to show now, if any. Later tips wait until they make sense: nothing to filter or copy
    /// before anything is labeled.</summary>
    public static Tip? Visible(TipStep step, bool hasPhotos, int labeledCount)
    {
        if (!hasPhotos) return null;
        return step switch
        {
            TipStep.Label => Tip.Label,
            TipStep.Filter => labeledCount > 0 ? Tip.Filter : null,
            TipStep.Copy => labeledCount > 0 ? Tip.Copy : null,
            _ => null,
        };
    }

    public static string Title(Tip tip) => tip switch
    {
        Tip.Label => "Pick the ones you like",
        Tip.Filter => "Now see only your picks",
        _ => "Copy your keepers off the card",
    };

    public static string Body(Tip tip) => tip switch
    {
        Tip.Label => "Press a number key to give a photo a color: 1 is red, 4 is green, any color you like works. Winnow moves on to the next photo for you.",
        Tip.Filter => "Press F to show just the photos you colored. Press F again to see them all.",
        _ => "Press Ctrl+A to select them, then drag them to a folder in the sidebar, or press Ctrl+E. These are copies: the photos on your card are never changed.",
    };
}

/// <summary>The app's copy of the tips' state. <paramref name="load"/> and <paramref name="save"/> read and write the
/// stored step (settings.json in the app, a field in tests).</summary>
public sealed class TipGuide(Func<int> load, Action<int> save)
{
    public TipStep Step { get; private set; } = Enum.IsDefined(typeof(TipStep), load()) ? (TipStep)load() : TipStep.Done;

    public event Action? Changed;

    public void Handle(TipEvent e)
    {
        var next = TipRules.Next(Step, e);
        if (next == Step) return;
        Step = next;
        save((int)next);
        Changed?.Invoke();
    }
}
