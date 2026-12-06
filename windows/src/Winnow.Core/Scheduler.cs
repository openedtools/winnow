namespace Winnow.Core;

/// <summary>A small work scheduler: higher priority first, newest first within a priority.
/// "Newest first" is what makes scrolling feel instant — whatever you're looking at now
/// jumps ahead of the background pre-cache of the whole folder.</summary>
public sealed class Scheduler
{
    private sealed class Job
    {
        public required string Key;
        public required int Priority;
        public required long Seq;
        public required Action Work;
    }

    private readonly List<Job> jobs = new();
    private readonly HashSet<string> queued = new();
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
            if (queued.Contains(key))
            {
                var existing = jobs.Find(j => j.Key == key);
                if (existing is not null && priority > existing.Priority) existing.Priority = priority;
                return false;
            }
            jobs.Add(new Job { Key = key, Priority = priority, Seq = ++seq, Work = work });
            queued.Add(key);
        }
        Pump();
        return true;
    }

    /// <summary>Raises the priority of a job that is still waiting. No-op if it's running or unknown.</summary>
    public void Bump(string key, int priority)
    {
        lock (gate)
        {
            var job = jobs.Find(j => j.Key == key);
            if (job is not null && priority > job.Priority) job.Priority = priority;
        }
    }

    /// <summary>Drops queued (not yet running) jobs whose key satisfies <paramref name="predicate"/>. Returns their keys.</summary>
    public List<string> Cancel(Func<string, bool> predicate)
    {
        lock (gate)
        {
            var removed = new List<string>();
            jobs.RemoveAll(j =>
            {
                if (!predicate(j.Key)) return false;
                removed.Add(j.Key);
                queued.Remove(j.Key);
                return true;
            });
            return removed;
        }
    }

    public void CancelAll() => Cancel(_ => true);

    private void Pump()
    {
        lock (gate)
        {
            while (running < maxConcurrent && BestIndex() is { } index)
            {
                var job = jobs[index];
                jobs.RemoveAt(index);
                queued.Remove(job.Key);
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

    private int? BestIndex()
    {
        int? best = null;
        for (int i = 0; i < jobs.Count; i++)
        {
            if (best is not { } b) { best = i; continue; }
            if (jobs[i].Priority > jobs[b].Priority || (jobs[i].Priority == jobs[b].Priority && jobs[i].Seq > jobs[b].Seq))
                best = i;
        }
        return best;
    }
}
