import Foundation

/// A small work scheduler: higher priority first, newest first within a priority.
/// "Newest first" is what makes scrolling feel instant — whatever you're looking at *now*
/// jumps ahead of the background pre-cache of the whole folder.
final class Scheduler {
    private struct Job {
        var priority: Int
        let seq: Int
        let work: () -> Void
    }

    private struct HeapEntry {
        let priority: Int
        let seq: Int
        let key: String
    }

    private var waiting: [String: Job] = [:]
    private var heap: [HeapEntry] = []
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
        if var existing = waiting[key] {
            if priority > existing.priority {
                existing.priority = priority
                waiting[key] = existing
                heapPush(HeapEntry(priority: priority, seq: existing.seq, key: key))
            }
            lock.unlock()
            return false
        }
        seq += 1
        waiting[key] = Job(priority: priority, seq: seq, work: work)
        heapPush(HeapEntry(priority: priority, seq: seq, key: key))
        lock.unlock()
        pump()
        return true
    }

    /// Raises the priority of a job that is still waiting. No-op if it's running or unknown.
    func bump(key: String, priority: Int) {
        lock.lock(); defer { lock.unlock() }
        if var existing = waiting[key], priority > existing.priority {
            existing.priority = priority
            waiting[key] = existing
            heapPush(HeapEntry(priority: priority, seq: existing.seq, key: key))
        }
    }

    /// Drops queued (not yet running) jobs whose key satisfies `predicate`. Returns their keys.
    @discardableResult
    func cancel(where predicate: (String) -> Bool) -> [String] {
        lock.lock(); defer { lock.unlock() }
        var removed: [String] = []
        for key in waiting.keys where predicate(key) {
            removed.append(key)
        }
        for key in removed {
            waiting.removeValue(forKey: key)
        }
        if waiting.isEmpty { heap.removeAll() }
        return removed
    }

    func cancelAll() { cancel(where: { _ in true }) }

    private func pump() {
        lock.lock()
        while running < maxConcurrent, let job = popNext() {
            running += 1
            queue.async { [self] in
                autoreleasepool { job.work() }
                lock.lock(); running -= 1; lock.unlock()
                pump()
            }
        }
        lock.unlock()
    }

    private func popNext() -> Job? {
        while let entry = heapPop() {
            if let job = waiting[entry.key],
               job.priority == entry.priority && job.seq == entry.seq {
                waiting.removeValue(forKey: entry.key)
                if waiting.isEmpty { heap.removeAll() }
                return job
            }
        }
        return nil
    }

    private static func isHigher(_ a: HeapEntry, than b: HeapEntry) -> Bool {
        a.priority > b.priority || (a.priority == b.priority && a.seq > b.seq)
    }

    private func heapPush(_ entry: HeapEntry) {
        heap.append(entry)
        var i = heap.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            if Self.isHigher(heap[i], than: heap[parent]) {
                heap.swapAt(i, parent)
                i = parent
            } else {
                break
            }
        }
    }

    private func heapPop() -> HeapEntry? {
        guard !heap.isEmpty else { return nil }
        if heap.count == 1 { return heap.removeLast() }
        let top = heap[0]
        heap[0] = heap.removeLast()
        var i = 0
        let count = heap.count
        while true {
            let left = 2 * i + 1
            let right = left + 1
            var best = i
            if left < count && Self.isHigher(heap[left], than: heap[best]) {
                best = left
            }
            if right < count && Self.isHigher(heap[right], than: heap[best]) {
                best = right
            }
            if best == i { break }
            heap.swapAt(i, best)
            i = best
        }
        return top
    }
}
