using System.Windows.Threading;

namespace Winnow.App.Services;

/// <summary>Collapses a burst of change notifications (a thumbnail finishing, a counter ticking…) into one refresh
/// on the UI thread, so a 5,000-photo card doesn't redraw the toolbar 5,000 times.</summary>
public sealed class Coalescer
{
    private readonly Dispatcher dispatcher;
    private readonly Action action;
    private bool pending;

    public Coalescer(Dispatcher dispatcher, Action action)
    {
        this.dispatcher = dispatcher;
        this.action = action;
    }

    public void Request()
    {
        if (pending) return;
        pending = true;
        dispatcher.BeginInvoke(DispatcherPriority.Normal, () =>
        {
            pending = false;
            action();
        });
    }
}
