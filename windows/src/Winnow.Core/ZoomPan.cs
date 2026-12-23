namespace Winnow.Core;

/// <summary>Where a zoomed photo sits along one side of the view: how far its middle is from the view's middle, as a
/// share of the photo's own length. A share, not pixels, so the same spot stays in view when a sharper copy, or the
/// next shot of a burst, has more pixels.</summary>
public static class ZoomPan
{
    /// <summary>The share, held back so the photo never leaves an empty gap at the edge of the view.</summary>
    public static double Clamp(double share, double photo, double view)
    {
        if (photo <= view || photo <= 0) return 0;
        double most = (photo - view) / 2 / photo;
        return Math.Clamp(share, -most, most);
    }

    /// <summary>The share after dragging by <paramref name="distance"/>, from what is really on screen. A picture that
    /// fits has nowhere to go: the share is kept for the bigger copy still loading.</summary>
    public static double Drag(double share, double distance, double photo, double view) =>
        photo <= view ? share : Clamp(Clamp(share, photo, view) + distance / photo, photo, view);
}
