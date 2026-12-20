using Winnow.Core;
using Xunit;

namespace Winnow.Core.Tests;

public class TipGuideTests
{
    private int stored;
    private TipGuide NewGuide() => new(() => stored, v => stored = v);

    [Fact]
    public void ANewUserStartsAtTheFirstTip() => Assert.Equal(TipStep.Label, NewGuide().Step);

    [Fact]
    public void TheStepSurvivesAQuit()
    {
        var guide = NewGuide();
        guide.Handle(TipEvent.GotIt);
        guide.Handle(TipEvent.GotIt);
        Assert.Equal(TipStep.Copy, NewGuide().Step);
    }

    [Fact]
    public void SkippedTipsStaySkipped()
    {
        NewGuide().Handle(TipEvent.Skip);
        var later = NewGuide();
        Assert.Equal(TipStep.Done, later.Step);
        Assert.Null(TipRules.Visible(later.Step, hasPhotos: true, labeledCount: 10));
    }

    [Fact]
    public void AStepFromANewerVersionCountsAsDone()
    {
        stored = 42;
        Assert.Equal(TipStep.Done, NewGuide().Step);
    }

    [Fact]
    public void ChangedFiresOnlyWhenTheStepMoves()
    {
        var guide = NewGuide();
        int changes = 0;
        guide.Changed += () => changes++;
        guide.Handle(TipEvent.Labeled(1));   // not enough to move on
        guide.Handle(TipEvent.Labeled(3));
        Assert.Equal(1, changes);
    }
}
