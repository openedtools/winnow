using Winnow.Core;

namespace Winnow.Core.Tests;

/// <summary>The same cases as BurstTests.swift.</summary>
public class BurstTests : TempDirTests
{
    /// <summary>One photo per number: the second it was taken, or null when the file didn't say.</summary>
    private Library At(bool advance, params double?[] seconds)
    {
        var photos = seconds.Select((_, i) => MakePhoto(i)).ToList();
        var lib = NewLibrary(photos, advance).Lib;
        for (int i = 0; i < seconds.Length; i++)
            lib.Photos[i].Captured = seconds[i] is { } s ? new DateTime(2026, 1, 1).AddSeconds(s) : null;
        lib.SetSelection(new[] { 0 }, 0);
        return lib;
    }

    private static List<int> Rejected(Library lib) => lib.Photos.Where(p => p.Rejected).Select(p => p.Id).ToList();

    [Fact]
    public void ShotsWithoutAPauseAreOneBurst()
    {
        var lib = At(false, 0, 10, 10, 11, 11, 12, 14, 15);
        Assert.Equal(new[] { 1, 2, 3, 4, 5 }, lib.Burst(3));
        Assert.Empty(lib.Burst(0));                              // on its own
        Assert.Empty(lib.Burst(6));                              // two shots are not a burst
    }

    [Fact]
    public void AShotWithoutATimeEndsABurst()
    {
        var lib = At(false, 10, 10, 10, null, 10, 10, 10);
        Assert.Equal(new[] { 0, 1, 2 }, lib.Burst(1));
        Assert.Empty(lib.Burst(3));
    }

    [Fact]
    public void KeepingOneRejectsOnlyUnmarkedShotsInOneUndo()
    {
        var lib = At(false, 10, 10, 11, 11, 50);
        lib.Photos[1].Rating = 3;
        lib.SetSelection(new[] { 2 }, 2);
        Assert.Equal(new[] { 0, 3 }, lib.Rejectable(2));
        lib.KeepFromBurst(2);
        Assert.Equal(new[] { 0, 3 }, Rejected(lib));
        Assert.Equal(2, lib.CursorId);                           // stays, to be given a color
        lib.Undo();
        Assert.Empty(Rejected(lib));
        Assert.Equal(3, lib.Photos[1].Rating);
        Assert.Equal(new[] { 2 }, Sorted(lib.Selection));        // the kept shot alone, so the next mark is for it
        Assert.Equal(2, lib.CursorId);
        lib.Redo();
        Assert.Equal(new[] { 0, 3 }, Rejected(lib));
        Assert.Equal(new[] { 2 }, Sorted(lib.Selection));
    }

    [Fact]
    public void UndoingOneMarkGoesBackToThatShotOfTheBurst()
    {
        var lib = At(true, 10, 10, 11, 11);
        lib.SetLabel(ColorLabel.Green);
        Assert.Equal(1, lib.CursorId);
        lib.Undo();
        Assert.Equal(0, lib.CursorId);
    }

    [Fact]
    public void RejectingAWholeBurstLeavesMarkedShotsAndMovesOn()
    {
        var lib = At(true, 10, 10, 11, 11, 50);
        lib.Photos[1].Rating = 3;
        lib.SetSelection(new[] { 2 }, 2);
        lib.RejectBurst(2);
        Assert.Equal(new[] { 0, 2, 3 }, Rejected(lib));
        Assert.Equal(4, lib.CursorId);                           // past the burst
        lib.Undo();
        Assert.Empty(Rejected(lib));
        Assert.Equal(new[] { 2 }, Sorted(lib.Selection));        // one step, back where it was
    }

    [Fact]
    public void RejectingAWholeBurstNeedsABurst()
    {
        var lib = At(false, 10, 50, 90);
        lib.RejectBurst(0);
        Assert.Empty(Rejected(lib));
    }

    [Fact]
    public void ARejectedShotCannotBeTheOneToKeep()
    {
        var lib = At(false, 10, 10, 10);
        lib.Photos[0].Rejected = true;
        lib.KeepFromBurst(0);
        Assert.Equal(new[] { 0 }, Rejected(lib));
    }

    [Fact]
    public void AColorThenMovesPastTheRejectedRest()
    {
        var lib = At(true, 10, 10, 11, 11, 50);
        lib.SetSelection(new[] { 1 }, 1);
        lib.KeepFromBurst(1);
        lib.SetLabel(ColorLabel.Green);
        Assert.Equal(4, lib.CursorId);
        Assert.Equal(ColorLabel.Green, lib.Photos[1].Label);
    }

    [Fact]
    public void KeepingFromASelectedBurstLeavesOnlyTheKeptShotSelected()
    {
        var lib = At(false, 10, 10, 11, 11);
        lib.SetSelection(new[] { 0, 1, 2, 3 }, 1);
        lib.KeepFromBurst(1);
        lib.SetLabel(ColorLabel.Green);
        Assert.Equal(new[] { 1 }, lib.Photos.Where(p => p.Label is not null).Select(p => p.Id));
    }

    [Theory]
    [InlineData(new double[] { 10, 10, 11, 11, 50 })]
    [InlineData(new double[] { 10, 10, 10, 50 })]
    public void AColorMovesPastTheRejectedRestAlsoWhenAFilterHidesTheKeptShot(double[] seconds)
    {
        var lib = At(true, seconds.Select(s => (double?)s).ToArray());
        lib.ToggleUnlabeledOnly();
        lib.SetSelection(new[] { 1 }, 1);
        lib.KeepFromBurst(1);
        lib.SetLabel(ColorLabel.Green);
        Assert.Equal(seconds.Length - 1, lib.CursorId);
    }

    [Fact]
    public void UndoingAKeepWhileTheKeptShotIsHiddenSelectsOneShot()
    {
        var lib = At(false, 10, 10, 11, 11);
        lib.SetSelection(new[] { 1 }, 1);
        lib.SetLabel(ColorLabel.Green);
        lib.KeepFromBurst(1);
        lib.ToggleUnlabeledOnly();
        lib.Undo();
        Assert.Single(lib.Selection);
        Assert.Empty(Rejected(lib));
    }

    // MARK: staying on the same spot while zoomed

    [Fact]
    public void ASmallThumbnailDoesNotLoseTheSpot()
    {
        double share = ZoomPan.Drag(0, -600, photo: 6000, view: 1200);
        Assert.Equal(-0.1, share, 6);
        Assert.Equal(0, ZoomPan.Clamp(share, photo: 480, view: 1200));     // the thumbnail is drawn in the middle...
        Assert.Equal(-0.1, ZoomPan.Drag(share, 5, photo: 480, view: 1200));  // ...a stray drag doesn't lose it...
        Assert.Equal(-0.1, ZoomPan.Clamp(share, photo: 6000, view: 1200)); // ...and the photo comes back to the spot
    }

    [Fact]
    public void DraggingStopsAtTheEdgeAndComesBackAtOnce()
    {
        double edge = ZoomPan.Drag(0, 99999, photo: 6000, view: 1200);
        Assert.Equal(0.4, edge, 6);
        Assert.Equal(0.3, ZoomPan.Drag(edge, -600, photo: 6000, view: 1200), 6);
    }

    // MARK: where the cursor goes

    [Theory, InlineData(true), InlineData(false)]
    public void TakingARejectBackInTheRejectedFilterGoesToTheNextReject(bool withAColor)
    {
        var lib = At(true, 10, 10, 10, 10, 50);
        lib.SelectAll(); lib.ToggleReject(); lib.ToggleRejectedOnly();
        lib.SetSelection(new[] { 1 }, 1);
        if (withAColor) lib.SetLabel(ColorLabel.Green); else lib.ToggleReject();
        Assert.Equal(2, lib.CursorId);
    }

    [Fact]
    public void ShiftAfterPickingAShotInTheStripStartsFromThatShot()
    {
        var lib = At(false, 10, 10, 10, 10, 10, 10);
        lib.MoveCursor(0);
        lib.SetSelection(new[] { 3 }, 3);           // what a click in the strip does
        lib.MoveCursor(1, extend: true);
        Assert.Equal(new[] { 3, 4 }, lib.TargetIds);
    }

    [Theory, InlineData(1, 3), InlineData(3, 1)]    // the cursor at either end of the selection
    public void MarkingSeveralUnderAFilterGoesToTheNextOneNotPastIt(int from, int to)
    {
        var lib = At(true, 10, 20, 30, 40, 50, 60, 70, 80);
        lib.ToggleUnlabeledOnly();
        lib.SetSelection(new[] { from }, from);
        lib.MoveCursor(to - from, extend: true);
        lib.SetLabel(ColorLabel.Red);
        Assert.Equal(4, lib.CursorId);
    }
}
