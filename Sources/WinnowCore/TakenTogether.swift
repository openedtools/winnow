import Foundation

/// Photos taken moments apart: the near copies that fill a phone's library. It goes by the time alone and never looks
/// at the pictures, so it only puts photos side by side for a person to choose from.
struct TakenTogether: Equatable {
    /// The most seconds between one photo and the next of the same moment. Longer joins different scenes into one.
    static let gap: TimeInterval = 3

    /// Each moment's photos, in the order they were given. Only moments with two photos or more.
    private(set) var runs: [[String]] = []
    private var places: [String: Int] = [:]

    init() {}

    /// `shots` in time order, either way round. A photo without a date ends the run it is in.
    init(_ shots: [(id: String, date: Date?)]) {
        var run: [String] = [], last: Date?
        func close() { if run.count > 1 { runs.append(run) }; run = [] }
        for shot in shots {
            if let last, let date = shot.date, abs(date.timeIntervalSince(last)) <= Self.gap {} else { close() }
            run.append(shot.id)
            last = shot.date
        }
        close()
        index()
    }

    var ids: [String] { runs.flatMap { $0 } }
    var count: Int { places.count }

    /// The photos of the same moment as this one, itself included. Empty when it was taken alone.
    func run(of id: String) -> [String] { places[id].map { runs[$0] } ?? [] }

    /// What keeping this photo would reject: the others of its moment that nobody has marked. Nothing when the photo
    /// itself is rejected.
    func rejectable(keeping id: String, marks: [String: MarkState]) -> [String] {
        guard marks[id]?.rejected != true else { return [] }
        return unmarked(with: id, marks: marks).filter { $0 != id }
    }

    /// What rejecting the whole moment would reject: every photo of it, this one too, that nobody has marked.
    func unmarked(with id: String, marks: [String: MarkState]) -> [String] {
        run(of: id).filter { (marks[$0] ?? .none).isEmpty }
    }

    /// What the button for that says. Never "all" when marked photos stay.
    static func rejectAllTitle(_ count: Int, of total: Int) -> String {
        count < total ? "Reject \(count) Unmarked" : total == 2 ? "Reject Both" : "Reject All \(total)"
    }

    /// Forgets deleted photos. A photo left alone is no longer a moment.
    mutating func remove(_ gone: Set<String>) {
        runs = runs.map { $0.filter { !gone.contains($0) } }.filter { $0.count > 1 }
        index()
    }

    private mutating func index() {
        places = [:]
        for (n, run) in runs.enumerated() { for id in run { places[id] = n } }
    }
}
