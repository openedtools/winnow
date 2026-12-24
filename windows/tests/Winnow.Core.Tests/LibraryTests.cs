using Winnow.Core;

namespace Winnow.Core.Tests;

public class LibraryTests : TempDirTests
{
    // MARK: navigation

    [Fact]
    public void ArrowNavigationClampsAtTheEnds()
    {
        var lib = NewLibrary(3).Lib;
        lib.MoveCursor(-1); Assert.Equal(0, lib.CursorId);
        lib.MoveCursor(1); lib.MoveCursor(1); lib.MoveCursor(1);
        Assert.Equal(2, lib.CursorId);
    }

    [Fact]
    public void ShiftExtendsAndShrinksSelection()
    {
        var lib = NewLibrary(10).Lib;
        lib.MoveCursor(1, extend: true); lib.MoveCursor(1, extend: true);
        Assert.Equal(new[] { 0, 1, 2 }, Sorted(lib.Selection));
        lib.MoveCursor(-1, extend: true);
        Assert.Equal(new[] { 0, 1 }, Sorted(lib.Selection));
    }

    [Fact]
    public void RowNavigationUsesColumnCount()
    {
        var lib = NewLibrary(10).Lib;
        lib.Columns = 4;
        lib.MoveRow(1); Assert.Equal(4, lib.CursorId);
        lib.MoveRow(1); Assert.Equal(8, lib.CursorId);
        lib.MoveRow(1); Assert.Equal(8, lib.CursorId);          // last row — stays put
        lib.MoveRow(-1); Assert.Equal(4, lib.CursorId);
        lib.MoveRow(-1); lib.MoveRow(-1); Assert.Equal(0, lib.CursorId);   // first row — stays put
    }

    [Fact]
    public void ShiftClickSelectsRangeAndControlClickToggles()
    {
        var lib = NewLibrary(10).Lib;
        lib.Click(2, shift: false, command: false);
        lib.Click(5, shift: true, command: false);
        Assert.Equal(new[] { 2, 3, 4, 5 }, Sorted(lib.Selection));
        lib.Click(9, shift: false, command: true);
        Assert.Contains(9, lib.Selection);
        lib.Click(3, shift: false, command: true);
        Assert.DoesNotContain(3, lib.Selection);
    }

    // MARK: labeling

    [Fact]
    public void ClosingAFolderForgetsUndo()
    {
        var lib = NewLibrary(2).Lib;
        lib.SetLabel(ColorLabel.Red); lib.SetLabel(ColorLabel.Blue); lib.Undo();
        lib.CloseFolder();
        Assert.False(lib.CanUndo); Assert.False(lib.CanRedo);
        lib.Undo(); lib.Redo();          // used to throw: the photos those steps name are gone
        Assert.Empty(lib.Photos);
    }

    [Fact]
    public void PressingTheSameLabelTwiceClearsIt()
    {
        var lib = NewLibrary(10).Lib;
        lib.SetLabel(ColorLabel.Red); Assert.Equal(ColorLabel.Red, lib.Photos[0].Label);
        lib.SetLabel(ColorLabel.Red); Assert.Null(lib.Photos[0].Label);
        lib.SetLabel(ColorLabel.Red); lib.SetLabel(ColorLabel.Blue);
        Assert.Equal(ColorLabel.Blue, lib.Photos[0].Label);      // a different color replaces it
    }

    [Fact]
    public void LabelsApplyToWholeSelection()
    {
        var lib = NewLibrary(10).Lib;
        lib.Click(1, false, false);
        lib.Click(3, true, false);
        lib.SetLabel(ColorLabel.Green);
        Assert.All(new[] { 1, 2, 3 }, i => Assert.Equal(ColorLabel.Green, lib.Photos[i].Label));
        Assert.Null(lib.Photos[0].Label);
        Assert.Equal(3, lib.LabeledCount);
        Assert.Equal(3, lib.LabelCounts[ColorLabel.Green]);
    }

    [Fact]
    public void AdvanceMovesToNextPhotoOnlyForSinglePhotoLabels()
    {
        var lib = NewLibrary(10, advance: true).Lib;
        lib.SetLabel(ColorLabel.Red);
        Assert.Equal(1, lib.CursorId);
        lib.Click(3, false, false);
        lib.Click(5, true, false);
        lib.SetLabel(ColorLabel.Blue);
        Assert.Equal(5, lib.CursorId);                           // multi-selection labeling must not advance
    }

    [Fact]
    public void AdvanceStopsAtTheLastPhoto()
    {
        var lib = NewLibrary(2, advance: true).Lib;
        lib.SetLabel(ColorLabel.Red); lib.SetLabel(ColorLabel.Red);
        Assert.Equal(1, lib.CursorId);
    }

    [Fact]
    public void RatingAndRejectInteract()
    {
        var lib = NewLibrary(10).Lib;
        lib.SetRating(4); Assert.Equal(4, lib.Photos[0].Rating);
        lib.SetRating(4); Assert.Equal(0, lib.Photos[0].Rating);  // same rating toggles off
        lib.SetRating(3); lib.ToggleReject();
        Assert.True(lib.Photos[0].Rejected);
        lib.SetRating(5);
        Assert.False(lib.Photos[0].Rejected);                     // rating a rejected photo un-rejects it
    }

    [Fact]
    public void AColorTakesARejectBack()
    {
        var lib = NewLibrary(10).Lib;
        lib.SetLabel(ColorLabel.Green); lib.ToggleReject();
        lib.SetLabel(ColorLabel.Green);
        Assert.False(lib.Photos[0].Rejected);
        Assert.Equal(ColorLabel.Green, lib.Photos[0].Label);      // the reject goes, not the color
        lib.ToggleReject(); lib.SetLabel(null, toggle: false);
        Assert.True(lib.Photos[0].Rejected);                      // clearing a color is no reason to keep a photo
    }

    [Fact]
    public void RejectedOnly()
    {
        var lib = NewLibrary(10).Lib;
        foreach (var id in new[] { 1, 4 }) { lib.Click(id, false, false); lib.ToggleReject(); }
        lib.ToggleRejectedOnly();
        Assert.Equal(new[] { 1, 4 }, lib.Visible);
        lib.ToggleHideRejected();
        Assert.DoesNotContain(1, lib.Visible);
        lib.ToggleRejectedOnly();
        lib.SetSelection(new[] { 1 }, 1); lib.SetLabel(ColorLabel.Red);
        Assert.Equal(new[] { 4 }, lib.Visible);
        lib.SetSelection(new[] { 4 }, 4); lib.ToggleReject();
        Assert.False(lib.Filter.IsActive);                        // nothing rejected any more: all photos again
        Assert.Equal(4, lib.CursorId);
    }

    // MARK: undo

    [Fact]
    public void UndoAndRedoRestoreExactPreviousState()
    {
        var lib = NewLibrary(10).Lib;
        lib.SetLabel(ColorLabel.Red); lib.SetLabel(ColorLabel.Blue); lib.SetRating(2);
        lib.Undo(); Assert.Equal(0, lib.Photos[0].Rating);
        lib.Undo(); Assert.Equal(ColorLabel.Red, lib.Photos[0].Label);
        lib.Undo(); Assert.Null(lib.Photos[0].Label);
        Assert.False(lib.CanUndo);
        lib.Redo(); Assert.Equal(ColorLabel.Red, lib.Photos[0].Label);
        Assert.True(lib.CanRedo);
        lib.SetLabel(ColorLabel.Green);
        Assert.False(lib.CanRedo);                                // a new action clears redo
    }

    // MARK: filtering

    [Fact]
    public void LabeledOnlyFilterAndCounts()
    {
        var lib = NewLibrary(10).Lib;
        lib.Click(2, false, false); lib.SetLabel(ColorLabel.Red);
        lib.Click(6, false, false); lib.SetLabel(ColorLabel.Blue);
        lib.ToggleLabeledOnly();
        Assert.Equal(2, lib.VisibleCount);
        Assert.Equal(10, lib.TotalCount);
        lib.ClearFilters();
        Assert.Equal(10, lib.VisibleCount);
    }

    [Fact]
    public void ColorFilterIsAnyOfSelectedColors()
    {
        var lib = NewLibrary(10).Lib;
        foreach (var (id, label) in new[] { (0, ColorLabel.Red), (1, ColorLabel.Blue), (2, ColorLabel.Red), (3, ColorLabel.Green) })
        {
            lib.Click(id, false, false); lib.SetLabel(label);
        }
        lib.ToggleColorFilter(ColorLabel.Red); Assert.Equal(2, lib.VisibleCount);
        lib.ToggleColorFilter(ColorLabel.Blue); Assert.Equal(3, lib.VisibleCount);
        lib.ToggleColorFilter(ColorLabel.Red); Assert.Equal(1, lib.VisibleCount);
    }

    [Fact]
    public void RelabelingUnderAFilterKeepsCursorOnTheNextPhoto()
    {
        var lib = NewLibrary(10, advance: true).Lib;
        foreach (var id in new[] { 0, 1, 2 }) { lib.Click(id, false, false); lib.SetLabel(ColorLabel.Red); }
        lib.ToggleColorFilter(ColorLabel.Red);
        Assert.Equal(new[] { 0, 1, 2 }, lib.Visible);
        lib.Click(1, false, false);
        lib.SetLabel(ColorLabel.Blue);                            // photo 1 leaves the red filter
        Assert.Equal(new[] { 0, 2 }, lib.Visible);
        Assert.Equal(2, lib.CursorId);                            // cursor lands on the photo that took its place — nothing skipped
    }

    /// <summary>The next photo slides into the place of the one that left, so it must be the one shown, not the one after.</summary>
    [Theory]
    [InlineData("label")]
    [InlineData("stars")]
    [InlineData("reject")]
    public void AMarkThatHidesThePhotoNeverSkipsTheNextOne(string kind)
    {
        var lib = NewLibrary(Enumerable.Range(0, 10).Select(i => MakePhoto(i, rating: 4)), advance: true).Lib;
        lib.SetFilter(kind switch
        {
            "label" => lib.Filter with { OnlyUnlabeled = true },
            "stars" => lib.Filter with { MinRating = 2 },
            _ => lib.Filter with { HideRejected = true },
        });
        void Mark()
        {
            if (kind == "label") lib.SetLabel(ColorLabel.Red);
            else if (kind == "stars") lib.SetRating(1);
            else lib.ToggleReject();
        }
        lib.Click(4, false, false);
        Mark();
        Assert.DoesNotContain(4, lib.Visible);
        Assert.Equal(5, lib.CursorId);
        lib.Click(9, false, false);
        Mark();
        Assert.Equal(8, lib.CursorId);                            // the last one left, so the one before it
    }

    [Fact]
    public void HideRejected()
    {
        var lib = NewLibrary(10).Lib;
        lib.Click(4, false, false); lib.ToggleReject();
        lib.SetFilter(lib.Filter with { HideRejected = true });
        Assert.Equal(9, lib.VisibleCount);
        Assert.DoesNotContain(4, lib.Visible);
    }

    [Fact]
    public void SortByCaptureTimeKeepsEveryPhoto()
    {
        var lib = NewLibrary(4).Lib;
        var baseTime = new DateTime(2026, 1, 1, 12, 0, 0, DateTimeKind.Utc);
        lib.Photos[0].Captured = baseTime.AddSeconds(30);
        lib.Photos[1].Captured = baseTime.AddSeconds(10);
        lib.Photos[2].Captured = baseTime.AddSeconds(20);
        lib.Photos[3].Captured = baseTime;
        lib.SetSort(SortKey.CaptureTime);
        Assert.Equal(new[] { 3, 1, 2, 0 }, lib.Visible);
    }

    private Photo Sized(int id, string name, long bytes, bool raw) => new()
    {
        Id = id, Path = Path.Combine(Dir, name), FileSize = bytes, IsRaw = raw,
        Modified = DateTimeOffset.FromUnixTimeSeconds(1_000_000 + id).UtcDateTime,
    };

    [Fact]
    public void SortByFileSizePutsTheLargestFirst()
    {
        var lib = NewLibrary(new[]
        {
            Sized(0, "a.ARW", 300, true), Sized(1, "b.ARW", 900, true),
            Sized(2, "c.JPG", 100, false), Sized(3, "d.ARW", 900, true),
        }).Lib;
        lib.SetSort(SortKey.FileSize);
        Assert.Equal(new[] { 1, 3, 0, 2 }, lib.Visible);          // ties keep name order
        Assert.Equal("File Size", SortKey.FileSize.DisplayName());
    }

    [Fact]
    public void FilterByFileTypeAndCountsPerType()
    {
        var lib = NewLibrary(new[]
        {
            Sized(0, "a.ARW", 1, true), Sized(1, "b.arw", 1, true), Sized(2, "c.JPG", 1, false),
            Sized(3, "d.DNG", 1, true), Sized(4, "e.jpeg", 1, false), Sized(5, "f.png", 1, false),
        }).Lib;

        Assert.Equal(new[] { ("ARW", 2), ("DNG", 1), ("JPEG", 1), ("JPG", 1), ("PNG", 1) },
                     lib.TypeCounts.Select(kv => (kv.Key, kv.Value)).ToArray());

        lib.SetFilter(lib.Filter with { FileType = "ARW" });
        Assert.Equal(new[] { 0, 1 }, lib.Visible);
        Assert.True(lib.Filter.IsActive);

        lib.SetFilter(lib.Filter with { FileType = PhotoFilter.AnyRaw });
        Assert.Equal(new[] { 0, 1, 3 }, lib.Visible);

        lib.ClearFilters();
        Assert.Equal(6, lib.VisibleCount);
    }

    [Fact]
    public void TheStarFilterShowsThatManyAndUp()
    {
        var lib = NewLibrary(6).Lib;
        for (int i = 1; i < 6; i++) { lib.SetSelection(new HashSet<int> { i }, i); lib.SetRating(i); }
        lib.SetFilter(lib.Filter with { MinRating = 4 });
        Assert.Equal(new[] { 4, 5 }, lib.Visible);
        Assert.True(lib.Filter.IsActive);

        lib.SetSelection(new HashSet<int> { 4 }, 4);
        lib.SetRating(1);
        Assert.Equal(new[] { 5 }, lib.Visible);                   // a photo rated lower leaves the view

        lib.ClearFilters();
        Assert.Equal(6, lib.VisibleCount);
        Assert.Equal(new[] { "Any Stars", "★★★ and up", "★★★★★" }, new[] { 0, 3, 5 }.Select(PhotoFilter.StarsTitle));
    }

    [Fact]
    public void StarredPhotosAreNeverOfferedForDeletionTogether()
    {
        Assert.False(new PhotoFilter().OffersDeleteShown);
        Assert.True(new PhotoFilter(OnlyUnlabeled: true).OffersDeleteShown);
        Assert.False(new PhotoFilter(OnlyUnlabeled: true, MinRating: 1).OffersDeleteShown);
    }

    [Fact]
    public void SelectionSummaryShowsTheFileSizeOrTheTotal()
    {
        var lib = NewLibrary(new[]
        {
            Sized(0, "a.ARW", 25 * 1024 * 1024, true), Sized(1, "b.ARW", 5 * 1024 * 1024 / 2, true), Sized(2, "c.JPG", 512 * 1024, false),
        }).Lib;
        lib.Click(0, false, false);
        Assert.Equal("a.ARW  ·  25 MB", lib.SelectionSummary);

        lib.Click(1, shift: false, command: true);
        Assert.Equal("2 selected  ·  27.5 MB", lib.SelectionSummary);
    }

    // MARK: select all / unlabeled filter / auto-advance

    [Fact]
    public void SelectAllSelectsTheWholeFolderNotJustTheScreen()
    {
        var lib = NewLibrary(500).Lib;
        lib.SelectAll();
        Assert.Equal(500, lib.Selection.Count);
        Assert.Equal(500, lib.SelectionCount);
        Assert.Equal(500, lib.TargetIds.Count);                   // a label command must reach every selected photo
        lib.SetLabel(ColorLabel.Red);
        Assert.Equal(500, lib.LabeledCount);
    }

    [Fact]
    public void SelectAllUnderAFilterSelectsEverythingShown()
    {
        var lib = NewLibrary(Enumerable.Range(0, 20).Select(i => MakePhoto(i, label: i % 4 == 0 ? ColorLabel.Green : null))).Lib;
        lib.ToggleUnlabeledOnly();
        Assert.Equal(15, lib.VisibleCount);
        lib.SelectAll();
        Assert.Equal(15, lib.Selection.Count);
        Assert.All(lib.Selection, id => Assert.Null(lib.Photos[id].Label));
    }

    [Fact]
    public void UnlabeledFilterShowsTheRestAndExcludesLabeled()
    {
        var lib = NewLibrary(Enumerable.Range(0, 10).Select(i => MakePhoto(i, label: i < 3 ? ColorLabel.Red : null))).Lib;
        Assert.Equal(7, lib.UnlabeledCount);
        lib.ToggleUnlabeledOnly();
        Assert.Equal(7, lib.VisibleCount);
        Assert.All(lib.Visible, id => Assert.Null(lib.Photos[id].Label));
        lib.ToggleLabeledOnly();                                  // switching filters replaces, not stacks
        Assert.Equal(3, lib.VisibleCount);
        Assert.False(lib.Filter.OnlyUnlabeled);
    }

    [Fact]
    public void AutoAdvanceCanBeToggledOff()
    {
        var t = NewLibrary(5, advance: true);
        var lib = t.Lib;
        lib.SetLabel(ColorLabel.Red); Assert.Equal(1, lib.CursorId);
        lib.ToggleAdvance();
        Assert.False(t.Settings.AdvanceAfterLabel);
        lib.SetLabel(ColorLabel.Red); Assert.Equal(1, lib.CursorId);   // stays put when auto-advance is off
        lib.ToggleAdvance();
        Assert.True(t.Settings.AdvanceAfterLabel);
    }

    // MARK: persistence

    [Fact]
    public void DecisionsAreWrittenToSidecarsAndBackToTheLocalStore()
    {
        var folder = Path.Combine(Dir, "shoot");
        var photos = new[] { RealPhoto(0, folder: folder), RealPhoto(1, folder: folder) };
        var t = NewLibrary(photos, sidecars: true);
        t.Lib.SetLabel(ColorLabel.Purple);
        t.Sidecars.Flush();

        var sidecar = XmpSidecar.PathFor(photos[0].Path);
        Assert.Equal(ColorLabel.Purple, XmpSidecar.Read(sidecar)?.Label);
        Assert.Equal((int)ColorLabel.Purple, t.Marks.State(photos[0].Fingerprint)?.Label);

        t.Lib.SetLabel(null, toggle: false);
        t.Sidecars.Flush();
        Assert.False(File.Exists(sidecar));
        Assert.Null(t.Marks.State(photos[0].Fingerprint));
    }

    [Fact]
    public void NoSidecarsAreWrittenWhenTurnedOff()
    {
        var folder = Path.Combine(Dir, "shoot");
        var photos = new[] { RealPhoto(0, folder: folder) };
        var t = NewLibrary(photos, sidecars: false);
        t.Lib.SetLabel(ColorLabel.Red);
        t.Sidecars.Flush();
        Assert.False(File.Exists(XmpSidecar.PathFor(photos[0].Path)));
        Assert.Equal((int)ColorLabel.Red, t.Marks.State(photos[0].Fingerprint)?.Label);   // …but the local backup still has it
    }

    // MARK: opening a folder end to end

    [Fact]
    public async Task OpenAsyncScansTheFolderAndSelectsTheFirstPhoto()
    {
        Touch("IMG_0002.ARW"); Touch("IMG_0001.ARW"); Touch("IMG_0010.ARW");
        var lib = NewLibrary(0).Lib;
        await lib.OpenAsync(Dir);
        Assert.False(lib.IsScanning);
        Assert.Equal(3, lib.TotalCount);
        Assert.Equal(new[] { "IMG_0001.ARW", "IMG_0002.ARW", "IMG_0010.ARW" }, lib.Photos.Select(p => p.Name));
        Assert.Equal(0, lib.CursorId);
        Assert.Equal(Path.GetFileName(Dir), lib.FolderTitle);
    }

    [Fact]
    public async Task OpenAsyncCanSelectAGivenFileAndLooksInsideSubfoldersWhenEmpty()
    {
        Touch(Path.Combine("DCIM", "100MSDCF", "DSC0001.ARW")); Touch(Path.Combine("DCIM", "100MSDCF", "DSC0002.ARW"));
        var lib = NewLibrary(0).Lib;
        await lib.OpenAsync(Dir, selecting: "DSC0002.ARW");
        Assert.Equal(2, lib.TotalCount);
        Assert.Equal(1, lib.CursorId);

        await lib.OpenAsync(Dir, deepFallback: false);
        Assert.Equal(0, lib.TotalCount);                          // browsing Home must not dive into everything
    }

    [Fact]
    public async Task AFolderDeletedOutsideWinnowIsClosedWithANotice()
    {
        var shoot = Path.Combine(Dir, "shoot");
        Touch("IMG_0001.ARW", folder: shoot); Touch("IMG_0002.ARW", folder: shoot);
        var lib = NewLibrary(0).Lib;
        await lib.OpenAsync(shoot);
        Assert.False(lib.CloseIfFolderGone());                    // still there: nothing happens
        Assert.Equal(2, lib.TotalCount);

        Directory.Delete(shoot, true);
        Assert.True(lib.CloseIfFolderGone());
        Assert.False(lib.HasFolder);
        Assert.Equal(0, lib.TotalCount);
        Assert.Contains("shoot", lib.Toast);
        Assert.False(lib.CloseIfFolderGone());                    // nothing open any more
    }

    [Fact]
    public async Task PullingTheCardClosesItsFolderAndTheSameCardReopensIt()
    {
        var card = Path.Combine(Dir, "CARD");
        var shoot = Path.Combine(card, "DCIM");
        Touch("IMG_0001.ARW", folder: shoot); Touch("IMG_0002.ARW", folder: shoot); Touch("IMG_0003.ARW", folder: shoot);
        var lib = NewLibrary(0).Lib;
        await lib.OpenAsync(shoot);
        lib.MoveCursor(2);

        Assert.False(lib.VolumeRemoved(Path.Combine(Dir, "CARD2")));      // another card: nothing happens
        Assert.True(lib.VolumeRemoved(card));
        Assert.False(lib.HasFolder);
        Assert.Equal(shoot, lib.PulledFolder);
        Assert.Equal("IMG_0003.ARW", lib.PulledCursorName);
        Assert.Contains("CARD", lib.Toast);
        Assert.Contains("labels are saved", lib.Toast);

        await lib.VolumeArrived(Path.Combine(Dir, "OTHER"));                // a different card: stays closed
        Assert.False(lib.HasFolder);
        await lib.VolumeArrived(card);
        Assert.Equal(shoot, lib.FolderPath);
        Assert.Equal(3, lib.TotalCount);
        Assert.Equal("IMG_0003.ARW", lib.CurrentPhoto?.Name);              // back where you were
        Assert.Null(lib.PulledFolder);
    }

    [Fact]
    public async Task OpeningAnotherFolderMeanwhileCancelsTheReopen()
    {
        var card = Path.Combine(Dir, "CARD"); var other = Path.Combine(Dir, "Pictures");
        Touch("IMG_0001.ARW", folder: card); Touch("IMG_0002.ARW", folder: other);
        var lib = NewLibrary(0).Lib;
        await lib.OpenAsync(card);
        lib.VolumeRemoved(card);
        await lib.OpenAsync(other);
        await lib.VolumeArrived(card);
        Assert.Equal(other, lib.FolderPath);
    }

    [Fact]
    public void IsInsideDoesNotConfuseSimilarNames()
    {
        Assert.True(Library.IsInside(Path.Combine(Dir, "CARD", "DCIM"), Path.Combine(Dir, "CARD")));
        Assert.False(Library.IsInside(Path.Combine(Dir, "CARD2", "DCIM"), Path.Combine(Dir, "CARD")));
    }

    private static PhotoStamp PlacePhoto(string path, long modifiedSecond)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, new byte[100]);
        File.SetLastWriteTimeUtc(path, DateTimeOffset.FromUnixTimeSeconds(modifiedSecond).UtcDateTime);
        return new PhotoStamp(path, 100, modifiedSecond);
    }

    [Fact]   // label changes made just before the pull are written when the card comes back
    public void FailedSidecarWritesAreRetriedWhenTheCardReturns()
    {
        var card = Path.Combine(Dir, "CARD");
        var photo = Path.Combine(card, "DCIM", "A.ARW"); var sidecar = Path.Combine(card, "DCIM", "A.xmp");
        var writer = new SidecarWriter();
        writer.Enqueue(sidecar, new PhotoStamp(photo, 100, 1_000_000), ColorLabel.Green, 2, false);
        writer.Flush();                                                      // folder missing: the write fails
        Assert.Equal(1, writer.FailedCount);

        PlacePhoto(photo, 1_000_000);
        Assert.Equal(0, writer.RetryFailed(card));
        Assert.Equal(ColorLabel.Green, XmpSidecar.Read(sidecar)?.Label);
        Assert.Equal(0, writer.FailedCount);
    }

    [Fact]   // quitting before the card comes back must not lose the label changes that couldn't be written
    public void UnwrittenSidecarsSurviveAQuit()
    {
        var store = Path.Combine(Dir, "unwritten.json");
        var card = Path.Combine(Dir, "CARD");
        var photo = Path.Combine(card, "DCIM", "A.ARW"); var sidecar = Path.Combine(card, "DCIM", "A.xmp");
        var before = new SidecarWriter(store);
        before.Enqueue(sidecar, new PhotoStamp(photo, 100, 1_000_000), ColorLabel.Blue, 4, false);
        before.Flush();
        Assert.True(File.Exists(store));

        var afterRelaunch = new SidecarWriter(store);
        Assert.Equal(1, afterRelaunch.FailedCount);
        PlacePhoto(photo, 1_000_000);
        Assert.Equal(0, afterRelaunch.RetryFailed(Path.Combine(card, "DCIM")));
        Assert.Equal(ColorLabel.Blue, XmpSidecar.Read(sidecar)?.Label);
        Assert.False(File.Exists(store), "nothing left to write");
    }

    [Fact]   // drive-letter paths only mean something on Windows; CI runs this suite there
    public void APhotoIsLookedForUnderTheCardsNewDriveLetter()
    {
        if (!OperatingSystem.IsWindows()) return;
        var stamp = new PhotoStamp(@"E:\DCIM\100MSDCF\A.ARW", 5, 7);
        Assert.Equal(@"F:\DCIM\100MSDCF\A.ARW", stamp.OnDrive(@"F:\").Path);
        Assert.Equal(@"DCIM\100MSDCF\A.ARW", PhotoStamp.PathOnDrive(stamp.Path));
        Assert.True(PhotoStamp.IsDriveRoot(@"F:\"));
        Assert.False(PhotoStamp.IsDriveRoot(@"F:\DCIM"));
    }

    [Fact]   // another card at the same drive letter gets nothing, and the job waits for its own card (not thrown away)
    public void FailedSidecarWritesWaitForTheirOwnCard()
    {
        var card = Path.Combine(Dir, "CARD");
        var photo = Path.Combine(card, "DCIM", "A.ARW"); var sidecar = Path.Combine(card, "DCIM", "A.xmp");
        var writer = new SidecarWriter();
        writer.Enqueue(sidecar, new PhotoStamp(photo, 100, 1_000_000), ColorLabel.Red, 5, false);
        writer.Flush();

        PlacePhoto(photo, 3_000_000);                                        // card B: same name and size, another shot
        writer.RetryFailed(card);
        Assert.False(File.Exists(sidecar));
        Assert.Equal(1, writer.FailedCount);

        PlacePhoto(photo, 1_000_000);                                        // card A is back
        writer.RetryFailed(card);
        Assert.Equal(ColorLabel.Red, XmpSidecar.Read(sidecar)?.Label);
        Assert.Equal(0, writer.FailedCount);
    }

    [Fact]   // labels set in another app while the card was out are newer than Winnow's unwritten change
    public void ASidecarEditedElsewhereMeanwhileIsNotOverwritten()
    {
        var card = Path.Combine(Dir, "CARD"); var away = Path.Combine(Dir, "away");
        var photo = Path.Combine(card, "DCIM", "A.ARW"); var sidecar = Path.Combine(card, "DCIM", "A.xmp");
        var stamp = PlacePhoto(photo, 1_000_000);
        XmpSidecar.Write(sidecar, ColorLabel.Green, 1, false);
        File.SetLastWriteTimeUtc(sidecar, new DateTime(2020, 1, 1, 0, 0, 0, DateTimeKind.Utc));
        var writer = new SidecarWriter { DelayMilliseconds = 60_000 };
        writer.Enqueue(sidecar, stamp, ColorLabel.Blue, 4, false);           // queued while the card is in
        Directory.Move(card, away);                                          // pulled before the write
        writer.Flush();
        Directory.Move(away, card);
        XmpSidecar.Write(sidecar, ColorLabel.Purple, 2, false);              // edited elsewhere meanwhile
        File.SetLastWriteTimeUtc(sidecar, new DateTime(2021, 1, 1, 0, 0, 0, DateTimeKind.Utc));

        writer.RetryFailed(card);
        Assert.Equal(ColorLabel.Purple, XmpSidecar.Read(sidecar)?.Label);
        Assert.Equal(0, writer.FailedCount);
    }

    [Fact]
    public async Task ADifferentCardWithTheSameNameIsNotReopened()
    {
        var card = Path.Combine(Dir, "CARD");
        var shoot = Path.Combine(card, "DCIM");
        PlacePhoto(Path.Combine(shoot, "IMG_0001.ARW"), 1_000_000);
        var lib = NewLibrary(0).Lib;
        await lib.OpenAsync(shoot);
        lib.VolumeRemoved(card);

        File.SetLastWriteTimeUtc(Path.Combine(shoot, "IMG_0001.ARW"), DateTimeOffset.FromUnixTimeSeconds(2_000_000).UtcDateTime);
        await lib.VolumeArrived(card);
        Assert.False(lib.HasFolder);
        Assert.Equal(shoot, lib.PulledFolder);                               // still waiting for the real card
    }

    [Fact]
    public void ToastIsSetAndRaisesPropertyChanged()
    {
        var lib = NewLibrary(3).Lib;
        var changed = new List<string?>();
        lib.PropertyChanged += (_, e) => changed.Add(e.PropertyName);
        lib.SetLabel(ColorLabel.Red);
        Assert.Equal("Red", lib.Toast);
        Assert.Contains(nameof(Library.Toast), changed);
        Assert.Contains(nameof(Library.LabeledCount), changed);
    }

    [Fact]
    public void GridEventsDescribeExactlyWhatChanged()
    {
        var lib = NewLibrary(10).Lib;
        var items = new List<int>();
        lib.ItemsChanged += ids => items.AddRange(ids);
        lib.Click(2, false, false); lib.Click(3, true, false);
        lib.SetLabel(ColorLabel.Red);
        Assert.Equal(new[] { 2, 3 }, Sorted(items));
    }
}
