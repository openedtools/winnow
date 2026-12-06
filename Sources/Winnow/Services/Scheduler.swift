import Foundation

/// A small work scheduler: higher priority first, newest first within a priority.
/// "Newest first" is what makes scrolling feel instant — whatever you're looking at *now*
/// jumps ahead of the background pre-cache of the whole folder.
final class Scheduler {
    private struct Job {
        let key: String
        var priority: Int
        let seq: Int
        let work: () -> Void
    }

    private var jobs: [Job] = []
    private var queued: Set<String> = []
    private var running = 0
    private var seq = 0
    private let lock = NSLock()
    private let maxConcurrent: Int
    private let queue: DispatchQueue

    init(maxConcurrent: Int, qos: DispatchQoS.QoSClass = .userInitiated) {
        self.maxConcurrent = maxConcurrent
        self.queue = DispatchQueue.global(qos: qos)
    }

    /// Returns true if the job was newly queued, false if `key` was already waiting
    /// (in which case its priority is raised if needed).
    @discardableResult
    func submit(key: String, priority: Int, work: @escaping () -> Void) -> Bool {
        lock.lock()
        if queued.contains(key) {
            if let i = jobs.firstIndex(where: { $0.key == key }), priority > jobs[i].priority {
                jobs[i].priority = priority
            }
            lock.unlock()
            return false
        }
        seq += 1
        jobs.append(Job(key: key, priority: priority, seq: seq, work: work))
        queued.insert(key)
        lock.unlock()
        pump()
        return true
    }

    /// Raises the priority of a job that is still waiting. No-op if it's running or unknown.
    func bump(key: String, priority: Int) {
        lock.lock(); defer { lock.unlock() }
        if let i = jobs.firstIndex(where: { $0.key == key }), priority > jobs[i].priority {
            jobs[i].priority = priority
        }
    }

    /// Drops queued (not yet running) jobs whose key satisfies `predicate`. Returns their keys.
    @discardableResult
    func cancel(where predicate: (String) -> Bool) -> [String] {
        lock.lock(); defer { lock.unlock() }
        var removed: [String] = []
        jobs.removeAll { job in
            if predicate(job.key) { removed.append(job.key); queued.remove(job.key); return true }
            return false
        }
        return removed
    }

    func cancelAll() { cancel(where: { _ in true }) }

    private func pump() {
        lock.lock()
        while running < maxConcurrent, let idx = bestIndex() {
            let job = jobs.remove(at: idx)
            queued.remove(job.key)
            running += 1
            queue.async { [self] in
                autoreleasepool { job.work() }
                lock.lock(); running -= 1; lock.unlock()
                pump()
            }
        }
        lock.unlock()
    }

    private func bestIndex() -> Int? {
        var best: Int?
        for i in jobs.indices {
            guard let b = best else { best = i; continue }
            if jobs[i].priority > jobs[b].priority ||
                (jobs[i].priority == jobs[b].priority && jobs[i].seq > jobs[b].seq) { best = i }
        }
        return best
    }
}
