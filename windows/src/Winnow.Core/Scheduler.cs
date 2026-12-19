namespace Winnow.Core;

/// <summary>A small work scheduler: higher priority first, newest first within a priority.
/// "Newest first" is what makes scrolling feel instant — whatever you're looking at now
/// jumps ahead of the background pre-cache of the whole folder.</summary>
public sealed class Scheduler
{
    private sealed class Job
    {
        public required int Priority;
        public required long Seq;
        public required Action Work;
    }

    private static readonly IComparer<(int Priority, long Seq)> MaxFirstComparer =
        Comparer<(int Priority, long Seq)>.Create((a, b) =>
        {
            int byPriority = b.Priority.CompareTo(a.Priority);
            return byPriority != 0 ? byPriority : b.Seq.CompareTo(a.Seq);
        });

    private readonly Dictionary<string, Job> waiting = new();
    private readonly PriorityQueue<string, (int Priority, long Seq)> heap = new(MaxFirstComparer);
    private readonly object gate = new();
    private readonly int maxConcurrent;
    private int running;
    private long seq;

    public Scheduler(int maxConcurrent) => this.maxConcurrent = Math.Max(1, maxConcurrent);

    /// <summary>Returns true if the job was newly queued, false if <paramref name="key"/> was already waiting
    /// (in which case its priority is raised if needed).</summary>
    public bool Submit(string key, int priority, Action work)
    {
        lock (gate)
        {
            if (waiting.TryGetValue(key, out var existing))
            {
                if (priority > existing.Priority)
                {
                    existing.Priority = priority;
                    heap.Enqueue(key, (priority, existing.Seq));
                }
                return false;
            }
            long s = ++seq;
            waiting[key] = new Job { Priority = priority, Seq = s, Work = work };
            heap.Enqueue(key, (priority, s));
        }
        Pump();
        return true;
    }

    /// <summary>Raises the priority of a job that is still waiting. No-op if it's running or unknown.</summary>
    public void Bump(string key, int priority)
    {
        lock (gate)
        {
            if (waiting.TryGetValue(key, out var job) && priority > job.Priority)
            {
                job.Priority = priority;
                heap.Enqueue(key, (priority, job.Seq));
            }
        }
    }

    /// <summary>Drops queued (not yet running) jobs whose key satisfies <paramref name="predicate"/>. Returns their keys.</summary>
    public List<string> Cancel(Func<string, bool> predicate)
    {
        lock (gate)
        {
            var removed = new List<string>();
            foreach (var key in waiting.Keys)
            {
                if (predicate(key)) removed.Add(key);
            }
            foreach (var key in removed)
            {
                waiting.Remove(key);
            }
            if (waiting.Count == 0) heap.Clear();
            return removed;
        }
    }

    public void CancelAll() => Cancel(_ => true);

    private void Pump()
    {
        lock (gate)
        {
            while (running < maxConcurrent && PopNext() is { } job)
            {
                running++;
                ThreadPool.UnsafeQueueUserWorkItem(_ =>
                {
                    try { job.Work(); }
                    catch { /* a failed job must never take the scheduler down */ }
                    finally
                    {
                        lock (gate) running--;
                        Pump();
                    }
                }, null);
            }
        }
    }

    private Job? PopNext()
    {
        while (heap.TryDequeue(out var key, out var entry))
        {
            if (waiting.TryGetValue(key, out var current)
                && current.Priority == entry.Priority
                && current.Seq == entry.Seq)
            {
                waiting.Remove(key);
                if (waiting.Count == 0) heap.Clear();
                return current;
            }
        }
        return null;
    }
}
