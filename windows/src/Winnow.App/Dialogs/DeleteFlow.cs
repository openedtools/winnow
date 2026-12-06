using System.Windows;
using Winnow.App.Services;
using Winnow.Core;

namespace Winnow.App.Dialogs;

/// <summary>The one place photos get deleted from disk. Always asks first, says exactly what will go,
/// defaults to the Recycle Bin, and warns when labeled or rated photos are in the set.</summary>
public static class DeleteFlow
{
    public static void ConfirmAndDelete(Window? owner, Library lib, IReadOnlyList<Photo> photos, string? reason = null)
    {
        if (photos.Count == 0) return;

        var plan = CardCleaner.MakePlan(photos);
        var volume = CardCleaner.VolumeInfo(photos[0].Path);
        var kept = Math.Max(0, lib.TotalCount - photos.Count);

        var dialog = new DeleteDialog(owner, photos.Count, plan, volume, kept, reason);
        dialog.ShowDialog();
        if (dialog.Choice is not { } mode) return;

        _ = RunAsync(lib, photos, mode);
    }

    private static async Task RunAsync(Library lib, IReadOnlyList<Photo> photos, DeleteMode mode)
    {
        try { await lib.DeleteAsync(photos, mode, new RecycleBinRemover()); }
        catch (Exception e) { lib.Flash($"Delete failed: {e.Message}", 8); }
    }
}

public sealed class DeleteDialog : DialogBase
{
    /// <summary>Null if the user cancelled.</summary>
    public DeleteMode? Choice { get; private set; }

    public DeleteDialog(Window? owner, int count, CardCleaner.Plan plan, (string Name, bool External) volume, int kept, string? reason)
        : base(owner, "Delete photos", 460)
    {
        var size = Format.Bytes(plan.Bytes);
        Body.Children.Add(Heading($"Delete {Format.Plural(count, "photo")}" + (volume.External ? $" from “{volume.Name}”?" : "?")));

        if (!string.IsNullOrEmpty(reason)) Body.Children.Add(Paragraph(reason));

        var freed = $"That frees {size} (RAW files, paired JPEGs and XMP sidecars)."
            + (kept > 0 ? $" The other {Format.Plural(kept, "photo")} {(kept == 1 ? "stays" : "stay")} untouched." : "");
        Body.Children.Add(Paragraph(freed));

        if (plan.Marked > 0)
            Body.Children.Add(Paragraph($"⚠ {plan.Marked} of these {(plan.Marked == 1 ? "has" : "have")} a color label or star rating.", Controls.Theme.Star));

        Body.Children.Add(Paragraph(volume.External
            ? "Memory cards and network drives have no Recycle Bin — Windows deletes files from them for good. This can’t be undone."
            : "Photos moved to the Recycle Bin can be restored from there.", bottom: 0));

        var cancel = Button("Cancel", () => DialogResult = false);
        var permanent = Button("Delete Permanently", () => { Choice = DeleteMode.Permanent; DialogResult = true; }, danger: true);
        if (volume.External)
            Body.Children.Add(ButtonRow(cancel, permanent));
        else
            Body.Children.Add(ButtonRow(cancel, permanent,
                Button("Move to Recycle Bin", () => { Choice = DeleteMode.Trash; DialogResult = true; }, primary: true)));

        CloseOnEscape();
    }
}
