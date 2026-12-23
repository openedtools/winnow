/// Photos picked by tapping, to label or copy together. Separate from `Library.selection`, which moves to a neighbor
/// when a filter hides the current photo: a photo nobody tapped must never end up in here.
struct Picks: Equatable {
    private(set) var ids: Set<Int> = []
    private var last: Int?

    init(_ first: Int? = nil) {
        if let first { toggle(first) }
    }

    /// Starts with everything from `start` to `id`, both included; just `id` when there is no start on screen.
    init(from start: Int?, to id: Int, in shown: [Int]) {
        last = start
        extend(to: id, in: shown)
    }

    mutating func toggle(_ id: Int) {
        if ids.remove(id) == nil { ids.insert(id) }
        last = id
    }

    /// Everything between the last photo tapped and `id`, both included, in the order on screen.
    mutating func extend(to id: Int, in shown: [Int]) {
        guard let to = shown.firstIndex(of: id) else { return }
        let from = last.flatMap { shown.firstIndex(of: $0) } ?? to
        ids.formUnion(shown[min(from, to)...max(from, to)])
        last = id
    }

    mutating func set(_ all: [Int]) { ids = Set(all); last = nil }

    /// Lets go of photos a filter has hidden, so what gets copied is always what is on screen.
    mutating func keep(_ shown: [Int]) {
        ids.formIntersection(shown)
        if let l = last, !shown.contains(l) { last = nil }
    }
}

extension MarkState {
    /// The marks every one of these has in common.
    static func shared(by all: [MarkState]) -> MarkState {
        guard let first = all.first else { return MarkState(label: nil, rating: 0, rejected: false) }
        return MarkState(label: all.allSatisfy { $0.label == first.label } ? first.label : nil,
                         rating: all.allSatisfy { $0.rating == first.rating } ? first.rating : 0,
                         rejected: all.allSatisfy(\.rejected))
    }
}
