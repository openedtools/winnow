using Winnow.Core;

namespace Winnow.Core.Tests;

public class SchedulerTests
{
    private static async Task Until(Func<bool> condition, int timeoutMs = 5000)
    {
        var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        while (!condition() && DateTime.UtcNow < deadline) await Task.Delay(10);
    }

    /// <summary>Newest-first within a priority is what makes scrolling feel instant.</summary>
    [Fact]
    public async Task HigherPriorityThenNewestRunsFirst()
    {
        var scheduler = new Scheduler(1);
        using var gate = new ManualResetEventSlim();
        var order = new List<string>();
        void Record(string s) { lock (order) order.Add(s); }

        scheduler.Submit("blocker", 0, () => gate.Wait());          // occupies the only worker
        await Task.Delay(100);
        scheduler.Submit("oldLow", 0, () => Record("oldLow"));
        scheduler.Submit("newLow", 0, () => Record("newLow"));
        scheduler.Submit("high", 10, () => Record("high"));
        gate.Set();

        await Until(() => { lock (order) return order.Count == 3; });
        Assert.Equal(new[] { "high", "newLow", "oldLow" }, order);
    }

    [Fact]
    public async Task BumpRaisesAWaitingJob()
    {
        var scheduler = new Scheduler(1);
        using var gate = new ManualResetEventSlim();
        var order = new List<string>();
        void Record(string s) { lock (order) order.Add(s); }

        scheduler.Submit("blocker", 0, () => gate.Wait());
        await Task.Delay(100);
        scheduler.Submit("a", 0, () => Record("a"));
        scheduler.Submit("b", 0, () => Record("b"));
        scheduler.Bump("a", 50);
        gate.Set();

        await Until(() => { lock (order) return order.Count == 2; });
        Assert.Equal(new[] { "a", "b" }, order);
    }

    [Fact]
    public async Task DuplicateKeysRunOnce()
    {
        var scheduler = new Scheduler(1);
        using var gate = new ManualResetEventSlim();
        int count = 0;
        scheduler.Submit("blocker", 0, () => gate.Wait());
        await Task.Delay(100);
        Assert.True(scheduler.Submit("x", 0, () => Interlocked.Increment(ref count)));
        Assert.False(scheduler.Submit("x", 5, () => Interlocked.Increment(ref count)));
        gate.Set();
        await Task.Delay(300);
        Assert.Equal(1, count);
    }

    [Fact]
    public async Task CancelRemovesQueuedJobs()
    {
        var scheduler = new Scheduler(1);
        using var gate = new ManualResetEventSlim();
        int count = 0;
        scheduler.Submit("blocker", 0, () => gate.Wait());
        await Task.Delay(100);
        scheduler.Submit("p|a", 0, () => Interlocked.Increment(ref count));
        scheduler.Submit("t|b", 0, () => Interlocked.Increment(ref count));
        var removed = scheduler.Cancel(k => k.StartsWith("p|"));
        Assert.Equal(new[] { "p|a" }, removed);
        gate.Set();
        await Task.Delay(300);
        Assert.Equal(1, count);
    }

    [Fact]
    public async Task AFailingJobDoesNotStopTheQueue()
    {
        var scheduler = new Scheduler(1);
        int count = 0;
        scheduler.Submit("boom", 0, () => throw new InvalidOperationException("nope"));
        scheduler.Submit("fine", 0, () => Interlocked.Increment(ref count));
        await Until(() => Volatile.Read(ref count) == 1);
        Assert.Equal(1, count);
    }

    [Fact]
    public async Task RandomizedOrderMatchesReferenceModel()
    {
        var scheduler = new Scheduler(1);
        using var gate = new ManualResetEventSlim();
        var order = new List<string>();
        void Record(string s) { lock (order) order.Add(s); }

        var reference = new Dictionary<string, (int Priority, long Seq)>();
        long refSeq = 0;
        var rng = new Random(12345);

        scheduler.Submit("blocker", 0, () => gate.Wait());
        await Task.Delay(100);

        const int keySpace = 40;
        for (int i = 0; i < 400; i++)
        {
            int op = rng.Next(10);
            var key = $"k{rng.Next(keySpace)}";
            int priority = rng.Next(20);

            if (op < 5)
            {
                bool added = scheduler.Submit(key, priority, () => Record(key));
                if (reference.TryGetValue(key, out var existing))
                {
                    Assert.False(added);
                    if (priority > existing.Priority)
                        reference[key] = (priority, existing.Seq);
                }
                else
                {
                    Assert.True(added);
                    reference[key] = (priority, ++refSeq);
                }
            }
            else if (op < 8)
            {
                scheduler.Bump(key, priority);
                if (reference.TryGetValue(key, out var existing) && priority > existing.Priority)
                    reference[key] = (priority, existing.Seq);
            }
            else
            {
                var targetKey = key;
                var removed = scheduler.Cancel(k => k == targetKey);
                if (reference.Remove(targetKey))
                    Assert.Equal(new[] { targetKey }, removed);
                else
                    Assert.Empty(removed);
            }
        }

        var expected = reference
            .OrderByDescending(kv => kv.Value.Priority)
            .ThenByDescending(kv => kv.Value.Seq)
            .Select(kv => kv.Key)
            .ToList();

        gate.Set();

        await Until(() => { lock (order) return order.Count >= expected.Count; });
        await Task.Delay(50);

        List<string> actual;
        lock (order) actual = new List<string>(order);
        Assert.Equal(expected, actual);
    }

    [Fact]
    public async Task BumpManyTimesAndCancelRunsNothing()
    {
        var scheduler = new Scheduler(1);
        using var gate = new ManualResetEventSlim();
        var order = new List<string>();
        void Record(string s) { lock (order) order.Add(s); }

        scheduler.Submit("blocker", 0, () => gate.Wait());
        await Task.Delay(100);
        scheduler.Submit("bumped", 0, () => Record("bumped"));
        for (int p = 1; p <= 50; p++)
            scheduler.Bump("bumped", p);
        scheduler.Submit("other", 5, () => Record("other"));

        var removed = scheduler.Cancel(k => k == "bumped");
        Assert.Equal(new[] { "bumped" }, removed);
        gate.Set();

        await Until(() => { lock (order) return order.Count >= 1; });
        await Task.Delay(100);

        List<string> actual;
        lock (order) actual = new List<string>(order);
        Assert.Equal(new[] { "other" }, actual);
    }
}

public class ExporterTests : TempDirTests
{
    private async Task<ExportJob> Run(IReadOnlyList<Photo> photos, string dest, ExportJob.Options? options = null)
    {
        var job = new ExportJob();
        await job.StartAsync(photos, dest, options);
        return job;
    }

    private Photo Make(string name, int bytes, ColorLabel? label = null, int rating = 0, List<string>? companions = null)
    {
        var path = Touch(name, bytes, Path.Combine(Dir, "src"));
        return new Photo
        {
            Id = 0, Path = path, FileSize = bytes, Modified = DateTime.UtcNow, IsRaw = true,
            Companions = companions ?? new(), Label = label, Rating = rating,
        };
    }

    [Fact]
    public async Task CopiesOriginalsAndLeavesThemUntouched()
    {
        var a = Make("A.ARW", 1000); var b = Make("B.ARW", 2000);
        var dest = Path.Combine(Dir, "out");
        var job = await Run(new[] { a, b }, dest);

        Assert.Equal(ExportJob.JobState.Finished, job.State);
        Assert.Equal(2, job.Copied);
        Assert.Empty(job.Failures);
        Assert.Equal(File.ReadAllBytes(a.Path), File.ReadAllBytes(Path.Combine(dest, "A.ARW")));
        Assert.True(File.Exists(a.Path));                            // originals are never moved
    }

    [Fact]
    public async Task CarriesPairedJpegAndStampsLabelIntoSidecar()
    {
        var jpg = Touch("A.JPG", 50, Path.Combine(Dir, "src"));
        var a = Make("A.ARW", 1000, ColorLabel.Red, 3, new() { jpg });
        var dest = Path.Combine(Dir, "out");
        await Run(new[] { a }, dest);

        Assert.True(File.Exists(Path.Combine(dest, "A.JPG")));
        var values = XmpSidecar.Read(Path.Combine(dest, "A.xmp"));
        Assert.Equal(ColorLabel.Red, values?.Label);
        Assert.Equal(3, values?.Rating);
    }

    [Fact]
    public async Task CanLeaveSidecarsAndPairsBehind()
    {
        var jpg = Touch("A.JPG", 50, Path.Combine(Dir, "src"));
        var a = Make("A.ARW", 1000, ColorLabel.Red, 0, new() { jpg });
        var dest = Path.Combine(Dir, "out");
        await Run(new[] { a }, dest, new ExportJob.Options { IncludeSidecars = false, IncludeCompanions = false, EmbedMarks = false });
        Assert.Equal(new[] { "A.ARW" }, Directory.GetFiles(dest).Select(Path.GetFileName));
    }

    [Fact]
    public async Task RunningTwiceSkipsFilesAlreadyThere()
    {
        var a = Make("A.ARW", 1000);
        var dest = Path.Combine(Dir, "out");
        await Run(new[] { a }, dest);
        var second = await Run(new[] { a }, dest);
        Assert.Equal(new[] { "A.ARW" }, Directory.GetFiles(dest).Select(Path.GetFileName));   // no duplicate A-1.ARW
        Assert.Empty(second.Failures);
    }

    [Fact]
    public async Task DifferentFileWithSameNameIsKeptNotOverwritten()
    {
        var a = Make("A.ARW", 1000);
        var dest = Path.Combine(Dir, "out");
        Touch("A.ARW", 7, dest);                                     // someone else's A.ARW
        await Run(new[] { a }, dest);
        Assert.Equal(7, new FileInfo(Path.Combine(dest, "A.ARW")).Length);   // existing file untouched
        Assert.Equal(1000, new FileInfo(Path.Combine(dest, "A-1.ARW")).Length);
    }

    [Fact]
    public async Task RunningTwiceCountsAlreadyThereAsSafe()
    {
        var a = Make("A.ARW", 1000);
        var dest = Path.Combine(Dir, "out");
        await Run(new[] { a }, dest);
        var second = await Run(new[] { a }, dest);
        Assert.Equal(0, second.Copied);
        Assert.Equal(1, second.Skipped);
        Assert.True(second.AllSafe);
    }

    [Fact]   // two bodies, uncompressed RAW, synced clocks: same name, size and second, different photo
    public async Task SameNameSizeAndTimeButDifferentPhotoIsCopied()
    {
        var a = Make("A.ARW", 200_000);
        var dest = Path.Combine(Dir, "out");
        Directory.CreateDirectory(dest);
        var other = Path.Combine(dest, "A.ARW");
        var bytes = File.ReadAllBytes(a.Path); bytes[^10] ^= 0xFF;          // differs only near the end
        File.WriteAllBytes(other, bytes);
        File.SetLastWriteTimeUtc(other, File.GetLastWriteTimeUtc(a.Path));
        var job = await Run(new[] { a }, dest);
        Assert.Equal(1, job.Copied);
        Assert.Equal(0, job.Skipped);
        Assert.Equal(File.ReadAllBytes(a.Path), File.ReadAllBytes(Path.Combine(dest, "A-1.ARW")));
    }

    [Fact]   // a camera-"protected" photo is read-only: it must copy, stay protected, and leave no hidden file behind
    public async Task AReadOnlyPhotoIsCopiedAndStaysProtected()
    {
        var a = Make("A.ARW", 1000);
        File.SetAttributes(a.Path, File.GetAttributes(a.Path) | FileAttributes.ReadOnly);
        var dest = Path.Combine(Dir, "out");
        try
        {
            var job = await Run(new[] { a }, dest);
            Assert.Empty(job.Failures);
            Assert.Equal(1, job.Copied);
            var copy = Path.Combine(dest, "A.ARW");
            Assert.True(File.GetAttributes(copy).HasFlag(FileAttributes.ReadOnly));
            Assert.Single(Directory.GetFiles(dest));
            File.SetAttributes(copy, FileAttributes.Normal);
        }
        finally { File.SetAttributes(a.Path, FileAttributes.Normal); }
    }

    [Fact]   // uncompressed RAWs are all one size and camera counters restart
    public async Task SameNameAndSizeFromAnotherShootIsNotSkipped()
    {
        var a = Make("A.ARW", 1000);
        var dest = Path.Combine(Dir, "out");
        var other = Touch("A.ARW", 1000, dest);
        File.SetLastWriteTimeUtc(other, new DateTime(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc));
        var job = await Run(new[] { a }, dest);
        Assert.Equal(1, job.Copied);
        Assert.Equal(0, job.Skipped);
        Assert.True(File.Exists(Path.Combine(dest, "A-1.ARW")));
    }

    [Fact]
    public async Task FinishedCopyLeavesNoTemporaryFiles()
    {
        var a = Make("A.ARW", 1000); var b = Make("B.ARW", 10);
        var dest = Path.Combine(Dir, "out");
        await Run(new[] { a, b }, dest);
        Assert.DoesNotContain(Directory.GetFiles(dest), f => f.EndsWith(ExportJob.PartialSuffix));
    }

    [Fact]
    public async Task LeftoverPartialFromACrashIsCleared()
    {
        var dest = Path.Combine(Dir, "out");
        var stale = Touch(".A.ARW" + ExportJob.PartialSuffix, 400, dest);
        File.SetLastWriteTimeUtc(stale, DateTime.UtcNow.AddHours(-1));
        var keep = Touch(".hidden-notes", 4, dest);
        await Run(new[] { Make("A.ARW", 1000) }, dest);
        Assert.False(File.Exists(stale));
        Assert.True(File.Exists(keep));                              // other hidden files are left alone
        Assert.Equal(1000, new FileInfo(Path.Combine(dest, "A.ARW")).Length);
    }

    [Fact]   // the Export dialog and a sidebar drop can copy into one folder at once
    public void APartialStillBeingWrittenIsLeftAlone()
    {
        var dest = Path.Combine(Dir, "out");
        var live = Touch(".B.ARW" + ExportJob.PartialSuffix, 400, dest);
        var old = Touch(".C.ARW" + ExportJob.PartialSuffix, 400, dest);
        File.SetLastWriteTimeUtc(old, DateTime.UtcNow.AddMinutes(-11));
        ExportJob.RemoveLeftoverPartials(dest);
        Assert.True(File.Exists(live));
        Assert.False(File.Exists(old));
    }

    [Fact]   // a missing sidecar means missing labels on the copy: reported, and no cleanup offer
    public async Task ASidecarThatCannotBeWrittenIsReported()
    {
        var a = Make("A.ARW", 1000, ColorLabel.Green);
        var dest = Path.Combine(Dir, "out");
        Directory.CreateDirectory(Path.Combine(dest, "A.xmp"));          // blocks the write
        var job = await Run(new[] { a }, dest);
        Assert.Equal(1, job.Copied);
        Assert.Single(job.Failures);
        Assert.False(job.AllSafe);
    }

    [Fact]
    public async Task PulledCardStopsTheJobWithOneReason()
    {
        var a = Make("A.ARW", 1000); var b = Make("B.ARW", 1000); var c = Make("C.ARW", 1000);
        Directory.Delete(Path.Combine(Dir, "src"), true);            // the card is gone
        var dest = Path.Combine(Dir, "out");
        var job = await Run(new[] { a, b, c }, dest);
        Assert.Equal(ExportJob.JobState.Finished, job.State);
        Assert.NotNull(job.StopReason);
        Assert.Empty(job.Failures);                                  // no per-photo error pile
        Assert.False(job.AllSafe);
        Assert.Empty(Directory.GetFiles(dest));
    }

    [Fact]
    public async Task MissingSingleFileIsAFailureNotAStop()
    {
        var a = Make("A.ARW", 1000); var b = Make("B.ARW", 1000);
        File.Delete(a.Path);
        var job = await Run(new[] { a, b }, Path.Combine(Dir, "out"));
        Assert.Null(job.StopReason);
        Assert.Single(job.Failures);
        Assert.Equal(1, job.Copied);
    }

    [Fact]   // choosing the card's own folder must not count the originals as "already copied"
    public async Task CopyingIntoTheOriginalsFolderStopsAndIsNotSafe()
    {
        var a = Make("A.ARW", 1000, ColorLabel.Red);
        var job = await Run(new[] { a }, Path.Combine(Dir, "src"));
        Assert.NotNull(job.StopReason);
        Assert.False(job.AllSafe);
        Assert.Equal(0, job.Skipped);
    }

    [Fact]
    public void DestinationRemovedStops()
    {
        var a = Make("A.ARW", 1000);
        Assert.IsType<ExportJob.CopyResult.Stop>(ExportJob.CopyOne(a.Path, Path.Combine(Dir, "gone")));
    }

    [Fact]
    public async Task ReportsProgressAndFinishes()
    {
        var photos = Enumerable.Range(0, 5).Select(i => Make($"P{i}.ARW", 100 + i)).ToList();
        var dest = Path.Combine(Dir, "out");
        var job = new ExportJob();
        int changes = 0, finished = 0;
        job.Changed += () => Interlocked.Increment(ref changes);
        job.Finished += () => Interlocked.Increment(ref finished);
        await job.StartAsync(photos, dest);
        Assert.Equal(1, finished);
        Assert.True(changes >= 5);
        Assert.Equal(1.0, job.Progress);
    }
}

public class CardCleanerTests : TempDirTests
{
    internal sealed class FuncRemover(Action<string, DeleteMode> action) : IFileRemover
    {
        public void Remove(string path, DeleteMode mode) => action(path, mode);
    }

    [Fact]
    public void FilesForPhotoIncludesJpegAndSidecar()
    {
        var p = RealPhoto(1, jpeg: true, sidecar: true);
        Assert.Equal(new[] { "IMG_0001.ARW", "IMG_0001.JPG", "IMG_0001.xmp" }.OrderBy(x => x),
                     CardCleaner.FilesFor(p).Select(Path.GetFileName).OrderBy(x => x));
    }

    [Fact]
    public void PlanTotalsSizeAndCountsMarkedPhotos()
    {
        var a = RealPhoto(1, label: ColorLabel.Red); var b = RealPhoto(2, rating: 3); var c = RealPhoto(3);
        var plan = CardCleaner.MakePlan(new[] { a, b, c });
        Assert.Equal(3, plan.Count);
        Assert.Equal(2, plan.Marked);
        Assert.Equal(1001 + 1002 + 1003, plan.Bytes);
    }

    [Fact]
    public void LeftoversNeverIncludeExportedLabeledOrRatedPhotos()
    {
        var kept = RealPhoto(1, label: ColorLabel.Red);
        var labeledNotCopied = RealPhoto(2, label: ColorLabel.Blue);
        var ratedNotCopied = RealPhoto(3, rating: 2);
        var plain = RealPhoto(4);
        var rejected = RealPhoto(5); rejected.Rejected = true;

        var leftovers = CardCleaner.Leftovers(new[] { kept, labeledNotCopied, ratedNotCopied, plain, rejected }, new[] { kept });
        Assert.Equal(new[] { 4, 5 }, leftovers.Select(p => p.Id));   // only plain and rejected photos are fair game
    }

    [Fact]
    public void PermanentDeleteRemovesRawJpegAndSidecar()
    {
        var p = RealPhoto(1, jpeg: true, sidecar: true); var keep = RealPhoto(2, jpeg: true, sidecar: true);
        var outcome = CardCleaner.Delete(new[] { p }, DeleteMode.Permanent, new PermanentRemover());
        Assert.Equal(new[] { 1 }, outcome.Deleted);
        Assert.Empty(outcome.Failures);
        Assert.All(CardCleaner.FilesFor(keep), f => Assert.True(File.Exists(f)));   // other photos are untouched
        Assert.False(File.Exists(p.Path));
        Assert.False(File.Exists(p.Companions[0]));
        Assert.False(File.Exists(XmpSidecar.PathFor(p.Path)));
    }

    [Fact]
    public void FailedRawDeleteKeepsItsSidecarAndJpeg()
    {
        var p = RealPhoto(1, jpeg: true, sidecar: true);
        var outcome = CardCleaner.Delete(new[] { p }, DeleteMode.Permanent, new FuncRemover((path, _) =>
        {
            if (path.EndsWith(".ARW")) throw new IOException("locked");
            File.Delete(path);
        }));
        Assert.Empty(outcome.Deleted);
        Assert.Single(outcome.Failures);
        Assert.True(File.Exists(p.Path) && File.Exists(p.Companions[0]) && File.Exists(XmpSidecar.PathFor(p.Path)),
                    "a photo that couldn't be deleted must keep its labels and JPEG");
    }

    [Fact]
    public void TrashModeAsksTheRemoverForTrashNotPermanent()
    {
        var p = RealPhoto(1, jpeg: true);
        var modes = new List<DeleteMode>();
        var outcome = CardCleaner.Delete(new[] { p }, DeleteMode.Trash, new FuncRemover((_, mode) => modes.Add(mode)));   // pretend-trash: nothing touched
        Assert.Equal(new[] { 1 }, outcome.Deleted);
        Assert.Equal(2, modes.Count);
        Assert.All(modes, m => Assert.Equal(DeleteMode.Trash, m));
    }

    [Fact]
    public void OneFailureDoesNotStopTheRest()
    {
        var a = RealPhoto(1); var b = RealPhoto(2); var c = RealPhoto(3);
        var outcome = CardCleaner.Delete(new[] { a, b, c }, DeleteMode.Permanent, new FuncRemover((path, _) =>
        {
            if (Path.GetFileName(path) == "IMG_0002.ARW") throw new IOException("locked");
            File.Delete(path);
        }));
        Assert.Equal(new[] { 1, 3 }, Sorted(outcome.Deleted));
        Assert.True(File.Exists(b.Path));
    }

    [Fact]
    public void PermanentRemoverRefusesTrashMode()
    {
        var p = RealPhoto(1);
        Assert.Throws<NotSupportedException>(() => new PermanentRemover().Remove(p.Path, DeleteMode.Trash));
        Assert.True(File.Exists(p.Path));
    }
}

public class LibraryDeleteAndCopyTests : TempDirTests
{
    [Fact]
    public async Task DeletingAllRejectedRemovesOnlyTheRejectsEvenWhenHidden()
    {
        var photos = Enumerable.Range(0, 5).Select(i => RealPhoto(i, jpeg: i == 3)).ToList();
        var lib = NewLibrary(photos).Lib;
        lib.Click(1, false, false); lib.ToggleReject();
        lib.Click(3, false, false); lib.ToggleReject();
        lib.SetFilter(lib.Filter with { HideRejected = true });          // rejects hidden from the grid

        var rejects = lib.RejectedPhotos();
        Assert.Equal(new[] { "IMG_0001.ARW", "IMG_0003.ARW" }, rejects.Select(p => p.Name));

        await lib.DeleteAsync(rejects, DeleteMode.Permanent, new PermanentRemover());

        Assert.Equal(new[] { "IMG_0000.ARW", "IMG_0002.ARW", "IMG_0004.ARW" }, lib.Photos.Select(p => p.Name));
        Assert.Equal(0, lib.RejectedCount);
        Assert.Empty(lib.RejectedPhotos());
        Assert.False(File.Exists(Path.Combine(Dir, "IMG_0003.JPG")));    // the paired JPEG goes with its RAW
        Assert.True(File.Exists(Path.Combine(Dir, "IMG_0002.ARW")));
    }

    [Fact]
    public async Task DeletingRepacksIdsAndKeepsKeepers()
    {
        var photos = Enumerable.Range(0, 6).Select(i => RealPhoto(i, label: i < 2 ? ColorLabel.Red : null)).ToList();
        var lib = NewLibrary(photos).Lib;
        lib.ToggleUnlabeledOnly();
        lib.SelectAll();
        await lib.DeleteAsync(lib.PhotosForDeletion(), DeleteMode.Permanent, new PermanentRemover());

        Assert.Equal(new[] { "IMG_0000.ARW", "IMG_0001.ARW" }, lib.Photos.Select(p => p.Name));
        Assert.Equal(new[] { 0, 1 }, lib.Photos.Select(p => p.Id));          // ids stay equal to list indices
        Assert.False(lib.Filter.IsActive);                                    // the emptied Unlabeled filter is cleared so the keepers show
        Assert.Equal(2, lib.VisibleCount);
        Assert.Equal(2, lib.TotalCount);
        Assert.True(File.Exists(photos[0].Path) && File.Exists(photos[1].Path));
        Assert.False(File.Exists(photos[5].Path));
        Assert.NotNull(lib.CursorId);
    }

    [Fact]   // a delete on a slow card finishes after another folder was opened: that folder is left alone
    public async Task ADeleteFinishingAfterAnotherFolderOpenedLeavesThatFolderAlone()
    {
        var photos = Enumerable.Range(0, 4).Select(i => RealPhoto(i)).ToList();
        var lib = NewLibrary(photos).Lib;
        var other = Enumerable.Range(0, 4).Select(i => RealPhoto(10 + i)).ToList();
        for (int i = 0; i < other.Count; i++) other[i].Id = i;                // a scanned folder numbers from 0
        var remover = new CardCleanerTests.FuncRemover((path, _) => { File.Delete(path); lib.Load(other); });   // opened meanwhile
        await lib.DeleteAsync(new[] { photos[1] }, DeleteMode.Permanent, remover);
        Assert.Equal(other.Select(p => p.Name), lib.Photos.Select(p => p.Name));
        Assert.False(File.Exists(photos[1].Path));
    }

    [Fact]   // another delete finishing in the middle renumbers the photos; each removes exactly its own
    public async Task TwoDeletesAtOnceRemoveExactlyTheirOwnPhotos()
    {
        var photos = Enumerable.Range(0, 5).Select(i => RealPhoto(i)).ToList();
        var lib = NewLibrary(photos).Lib;
        var remover = new CardCleanerTests.FuncRemover((path, _) =>
        {
            if (path == photos[3].Path)
                lib.DeleteAsync(new[] { photos[0] }, DeleteMode.Permanent, new PermanentRemover()).GetAwaiter().GetResult();
            File.Delete(path);
        });
        await lib.DeleteAsync(new[] { photos[1], photos[3] }, DeleteMode.Permanent, remover);
        Assert.Equal(new[] { "IMG_0002.ARW", "IMG_0004.ARW" }, lib.Photos.Select(p => p.Name));
        Assert.Equal(new[] { 0, 1 }, lib.Photos.Select(p => p.Id));
    }

    [Fact]
    public async Task DeletingTheCursorPhotoMovesToANeighbor()
    {
        var photos = Enumerable.Range(0, 4).Select(i => RealPhoto(i)).ToList();
        var lib = NewLibrary(photos).Lib;
        lib.Click(1, false, false);
        await lib.DeleteAsync(new[] { photos[1] }, DeleteMode.Permanent, new PermanentRemover());
        Assert.Equal(3, lib.Photos.Count);
        Assert.Equal("IMG_0002.ARW", lib.CurrentPhoto?.Name);
    }

    [Fact]
    public async Task DeleteReportsFailuresAndKeepsThosePhotosInTheList()
    {
        var photos = Enumerable.Range(0, 3).Select(i => RealPhoto(i)).ToList();
        var lib = NewLibrary(photos).Lib;
        var remover = new FailingRemover("IMG_0001.ARW");
        var outcome = await lib.DeleteAsync(photos, DeleteMode.Permanent, remover);
        Assert.Single(outcome.Failures);
        Assert.Equal(new[] { "IMG_0001.ARW" }, lib.Photos.Select(p => p.Name));
        Assert.Contains("could not be removed", lib.Toast);
    }

    private sealed class FailingRemover(string failName) : IFileRemover
    {
        public void Remove(string path, DeleteMode mode)
        {
            if (Path.GetFileName(path) == failName) throw new IOException("in use");
            File.Delete(path);
        }
    }

    [Fact]
    public async Task CopyPhotosToAFolderCopiesAndRefusesTheSourceFolder()
    {
        var src = Path.Combine(Dir, "src");
        RealPhoto(1, sidecar: true, folder: src); RealPhoto(2, folder: src);
        var t = NewLibrary(0); var lib = t.Lib;
        await lib.OpenAsync(src);
        Assert.Equal(2, lib.TotalCount);
        var dest = Path.Combine(Dir, "selects");
        Directory.CreateDirectory(dest);

        await lib.CopyPhotos(new[] { 0, 1 }, src);
        Assert.Null(lib.CopyJob);                                              // dropping on the folder you're already in does nothing
        Assert.Equal("Those photos are already in this folder", lib.Toast);

        await lib.CopyPhotos(new[] { 0, 1 }, dest);
        Assert.True(File.Exists(Path.Combine(dest, "IMG_0001.ARW")));
        Assert.True(File.Exists(Path.Combine(dest, "IMG_0002.ARW")));
        Assert.True(File.Exists(Path.Combine(dest, "IMG_0001.xmp")));          // sidecar comes along
        Assert.True(File.Exists(Path.Combine(src, "IMG_0001.ARW")) && File.Exists(Path.Combine(src, "IMG_0002.ARW")));   // originals stay put
        Assert.Contains("Copied 2 photos to selects", lib.Toast);
    }
}

public class FolderBrowserTests : TempDirTests
{
    [Fact]
    public void SubfoldersAreSortedLikeExplorerAndSkipHidden()
    {
        foreach (var name in new[] { "b", "a10", "a2", ".hidden", "$Recycle.Bin" })
            Directory.CreateDirectory(Path.Combine(Dir, name));
        Touch("file.txt");
        Assert.Equal(new[] { "a2", "a10", "b" }, FolderBrowser.Subfolders(Dir).Select(Path.GetFileName));
    }

    [Fact]
    public void CreateFolderSanitizesNames()
    {
        var path = FolderBrowser.CreateFolder("  2026/Selects  ", Dir);
        Assert.Equal("2026-Selects", Path.GetFileName(path));
        Assert.True(Directory.Exists(path));
        Assert.Throws<ArgumentException>(() => FolderBrowser.CreateFolder("   ", Dir));
        Assert.Throws<ArgumentException>(() => FolderBrowser.CreateFolder("..", Dir));
    }

    [Fact]
    public void VolumeRootDetection()
    {
        var root = Path.GetPathRoot(Dir)!;
        Assert.True(FolderBrowser.IsVolumeRoot(root));
        Assert.False(FolderBrowser.IsVolumeRoot(Dir));
    }

    [Fact]
    public void IsInsideKnowsParentsAndSiblings()
    {
        var a = Path.Combine(Dir, "a");
        Assert.True(FolderBrowser.IsInside(Dir, a));
        Assert.True(FolderBrowser.IsInside(a, a));
        Assert.False(FolderBrowser.IsInside(a, Path.Combine(Dir, "ab")));
        Assert.False(FolderBrowser.IsInside(a, Dir));
    }

    [Fact]
    public void FavoritesOnlyListFoldersThatExist()
    {
        Assert.All(FolderBrowser.Favorites(), f => Assert.True(Directory.Exists(f.Path)));
    }
}
