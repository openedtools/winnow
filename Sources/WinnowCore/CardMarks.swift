import Foundation

/// Marks made over Wi-Fi, for the same photos on the card once it is in a reader. The camera's list and the card
/// describe a photo differently, so a pair has to agree on more than the name: cameras restart their numbering.
extension CameraMarks {
    /// The photos here that have no marks of their own but were marked in the camera's list. Reads the capture time
    /// from each photo with a matching name, so call it off the main thread.
    func found(on photos: [Photo], meta: (URL) -> PhotoMeta? = ExifReader.meta) -> [URL: MarkState] {
        let seen = Dictionary(grouping: marked(), by: \.stem)
        guard !seen.isEmpty else { return [:] }
        var found: [URL: MarkState] = [:]
        for photo in photos where photo.markState.isEmpty {
            guard let named = seen[photo.stem.lowercased()] else { continue }
            let captured = meta(photo.url)?.captured
            let same = named.filter { $0.isSame(as: photo, captured: captured) }
            // The camera may list the RAW and the JPEG of one shot apart. Marked differently, the one with this
            // file's own name counts; without one there is no telling, so neither does.
            let own = same.filter { $0.title.lowercased() == photo.name.lowercased() }
            let marks = (own.isEmpty ? same : own).map(\.marks)
            if let first = marks.first, marks.allSatisfy({ $0 == first }) { found[photo.url] = first }
        }
        return found
    }

    private struct Marked {
        let title: String, date: String, size: Int64?, marks: MarkState
        var stem: String { (title as NSString).deletingPathExtension.lowercased() }

        func isSame(as photo: Photo, captured: Date?) -> Bool {
            guard let captured else { return false }
            let digits = Array(date.filter(\.isASCII).filter(\.isNumber).prefix(14)).map(String.init)
            guard digits.count >= 8 else { return false }
            func part(_ r: Range<Int>) -> String { digits[r].joined() }
            let day = "\(part(0..<4)):\(part(4..<6)):\(part(6..<8))"
            if digits.count == 14 {
                // Both times are the camera's clock. A card's file times count in steps of two seconds.
                guard let time = ExifReader.parseDate("\(day) \(part(8..<10)):\(part(10..<12)):\(part(12..<14))") else { return false }
                return abs(time.timeIntervalSince(captured)) <= 2
            }
            // Only a day: the file must also be the same size to the byte.
            guard let size, let start = ExifReader.parseDate("\(day) 00:00:00"),
                  Calendar.current.isDate(start, inSameDayAs: captured) else { return false }
            return photo.fileSize == size || photo.companions.contains { PhotoStamp.current($0.path)?.size == size }
        }
    }

    private func marked() -> [Marked] {
        all.compactMap { key, entry in
            let parts = key.components(separatedBy: "|")      // model|title|date|size, see `key(model:title:date:size:)`
            guard parts.count >= 4, !entry.marks.isEmpty else { return nil }
            return Marked(title: parts[parts.count - 3], date: parts[parts.count - 2], size: Int64(parts[parts.count - 1]),
                          marks: entry.marks)
        }
    }
}
