import Foundation
import ImageIO
import Network

/// One photo the camera offers over Wi-Fi.
struct CameraPhoto: Identifiable, Hashable {
    let id: String              // the camera's object id
    let title: String           // file name, such as DSC01234.JPG
    let date: Date?
    let dateText: String?       // the date as the camera wrote it
    let original: Rendition?    // the photo as shot; Sony cameras leave this out for RAW
    let preview: Rendition?     // the largest smaller JPEG (about 2 megapixels)
    let thumbnail: URL?

    struct Rendition: Hashable {
        let url: URL
        let size: Int64?
        let mime: String
    }

    /// What a download fetches: the original when the camera offers it, else its biggest preview.
    var best: Rendition? { original ?? preview }

    func rendition(_ size: CameraDownloadSize) -> Rendition? { size == .smaller ? preview ?? original : best }
    var isPreviewOnly: Bool { original == nil && preview != nil }
}

/// What to bring over: the photo as shot, or the camera's own smaller JPEG, which leaves the big file on the camera.
enum CameraDownloadSize: String {
    case full, smaller
}

enum CameraError: LocalizedError {
    case notFound
    case noContentDirectory
    case badAnswer(String)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "Winnow can't find the camera. On the camera, choose Send to Smartphone, then join the Wi-Fi network it shows (it starts with DIRECT-) in this \(ThisDevice.name)'s Settings, and come back."
        case .noContentDirectory:
            return "The camera answered, but it isn't sharing photos right now. On the camera, choose Send to Smartphone ▸ Select on Smartphone."
        case .badAnswer(let what):
            return "The camera sent something Winnow didn't expect (\(what)). Tap Details to see it."
        }
    }
}

/// Talks to a Sony camera in Send to Smartphone mode. The camera makes its own Wi-Fi network and shares its photos
/// the way a media server shares with a TV (UPnP: a description file, then ContentDirectory "Browse" requests).
/// Winnow only reads: it never changes anything on the camera.
///
/// Everything stays on the camera's own network: the camera's address is tried directly (no multicast), and the
/// session refuses cellular data, so nothing goes to the internet.
final class CameraLink {
    struct Info {
        let name: String
        let model: String
        let base: URL               // http://camera:port
        let contentDirectory: URL
        let pushList: URL?
    }

    /// A running record of what the camera said, for the Details screen and the README.
    private(set) var log: [String] = []
    private(set) var info: Info?
    var onLog: ((String) -> Void)?

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.allowsCellularAccess = false
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 600
        c.httpMaximumConnectionsPerHost = 4
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    static let port = 64321
    static let descriptionPaths = ["/DmsDesc.xml", "/dd.xml", "/DmsDescPush.xml"]

    func note(_ line: String) {
        log.append(line)
        onLog?(line)
    }

    // MARK: - Finding the camera

    /// Tries the addresses Sony cameras use, then the router address of the Wi-Fi the iPad is on, then asks that
    /// address directly over SSDP (one unicast question, no multicast) where its description lives.
    func connect() async throws -> Info {
        var hosts = ["192.168.122.1"]
        #if DEBUG
        // Simulator runs against a stand-in server on the Mac: WINNOW_CAMERA_HOST=127.0.0.1
        if let test = ProcessInfo.processInfo.environment["WINNOW_CAMERA_HOST"] { hosts.insert(test, at: 0) }
        #endif
        if let gateway = Self.wifiRouterGuess(), !hosts.contains(gateway) { hosts.append(gateway) }
        if !hosts.contains("10.0.0.1") { hosts.append("10.0.0.1") }
        note("\(ThisDevice.name) Wi-Fi address: \(Self.wifiAddress() ?? "none")")

        for host in hosts {
            for path in Self.descriptionPaths {
                guard let url = URL(string: "http://\(host):\(Self.port)\(path)") else { continue }
                do {
                    let found = try await describe(url)
                    info = found
                    return found
                } catch let error as URLError {
                    // Nothing answers at that address: its other paths won't either.
                    note("\(host): \(error.localizedDescription)")
                    break
                } catch {
                    continue
                }
            }
        }
        // Ask each address at once where its media server is.
        let locations = await withTaskGroup(of: (String, String?).self) { group in
            for host in hosts { group.addTask { (host, await Self.ssdpLocation(host: host)) } }
            var all: [(String, String?)] = []
            for await answer in group { all.append(answer) }
            return all
        }
        for (host, location) in locations {
            guard let location else { note("No SSDP answer from \(host)"); continue }
            note("SSDP from \(host) says: \(location)")
            if let url = URL(string: location), let found = try? await describe(url) { info = found; return found }
        }
        throw CameraError.notFound
    }

    private func describe(_ url: URL) async throws -> Info {
        let (data, response) = try await get(url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        note("GET \(url.absoluteString) → \(status), \(data.count) bytes")
        guard status == 200 else { throw CameraError.badAnswer("status \(status)") }
        note(String(decoding: data.prefix(6000), as: UTF8.self))
        guard let parsed = Self.parseDescription(data, at: url) else { throw CameraError.noContentDirectory }
        note("Camera: \(parsed.name) (\(parsed.model)); photos at \(parsed.contentDirectory.absoluteString)")
        return parsed
    }

    static func parseDescription(_ data: Data, at url: URL) -> Info? {
        guard let doc = XMLNode.parse(data), let device = doc.first("device") else { return nil }
        var base = URL(string: "/", relativeTo: url)!.absoluteURL
        if let b = doc.first("URLBase")?.trimmedText, let u = URL(string: b) { base = u }
        var directory: URL?
        var push: URL?
        for service in doc.all("service") {
            let type = service.child("serviceType")?.trimmedText ?? ""
            guard let control = service.child("controlURL")?.trimmedText,
                  let controlURL = URL(string: control, relativeTo: base)?.absoluteURL else { continue }
            if type.contains("ContentDirectory") { directory = controlURL }
            if type.contains("XPushList") { push = controlURL }
        }
        guard let directory else { return nil }
        let name = device.child("friendlyName")?.trimmedText ?? "Camera"
        let model = device.child("modelName")?.trimmedText ?? name
        let root = URL(string: "/", relativeTo: directory)!.absoluteURL
        return Info(name: name, model: model, base: root, contentDirectory: directory,
                    pushList: push ?? URL(string: "/upnp/control/XPushList", relativeTo: root)?.absoluteURL)
    }

    // MARK: - Listing photos

    /// Every photo the camera offers. "Select on This Device" puts the chosen shots under PushRoot; "Select on
    /// Smartphone" shares the whole card under PhotoRoot. Folders (by date) are walked into.
    func listPhotos(progress: @escaping (Int) -> Void) async throws -> [CameraPhoto] {
        guard let info else { throw CameraError.notFound }
        await transfer("X_TransferStart", body: "")
        var photos: [CameraPhoto] = []
        for root in ["PushRoot", "PhotoRoot"] {
            do {
                try await walk(root, depth: 0, into: &photos, at: info.contentDirectory, progress: progress)
            } catch {
                note("Browse \(root) failed: \(error.localizedDescription)")
            }
            if !photos.isEmpty { note("Using \(root): \(photos.count) photos"); break }
        }
        // Newest first, like a camera's own playback.
        return photos.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private var loggedSample = false

    private func walk(_ id: String, depth: Int, into photos: inout [CameraPhoto], at control: URL,
                      progress: @escaping (Int) -> Void) async throws {
        var start = 0
        while true {
            let page = try await browse(id, start: start, count: 100, at: control)
            for folder in page.folders where depth < 5 {
                try await walk(folder, depth: depth + 1, into: &photos, at: control, progress: progress)
            }
            photos += page.photos
            progress(photos.count)
            start += page.returned
            if page.returned == 0 || start >= page.total { break }
        }
    }

    struct BrowsePage {
        var folders: [String] = []
        var photos: [CameraPhoto] = []
        var returned = 0
        var total = 0
    }

    private func browse(_ id: String, start: Int, count: Int, at control: URL) async throws -> BrowsePage {
        let body = """
        <?xml version="1.0" encoding="utf-8"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:Browse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">\
        <ObjectID>\(Self.escape(id))</ObjectID><BrowseFlag>BrowseDirectChildren</BrowseFlag><Filter>*</Filter>\
        <StartingIndex>\(start)</StartingIndex><RequestedCount>\(count)</RequestedCount><SortCriteria></SortCriteria>\
        </u:Browse></s:Body></s:Envelope>
        """
        var request = URLRequest(url: control)
        request.httpMethod = "POST"
        request.setValue("\"urn:schemas-upnp-org:service:ContentDirectory:1#Browse\"", forHTTPHeaderField: "SOAPACTION")
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        note("Browse \(id) from \(start) → \(status), \(data.count) bytes")
        guard status == 200 else {
            note(String(decoding: data.prefix(1500), as: UTF8.self))
            throw CameraError.badAnswer("Browse \(id): status \(status)")
        }
        guard let page = Self.parseBrowse(data, base: control) else {
            note(String(decoding: data.prefix(3000), as: UTF8.self))
            throw CameraError.badAnswer("Browse \(id): unreadable")
        }
        if !loggedSample, let result = XMLNode.parse(data)?.first("Result")?.text {
            loggedSample = page.photos.count > 0
            note("Sample of what \(id) holds:\n" + String(result.prefix(page.photos.isEmpty ? 2000 : 4000)))
        }
        note("  \(page.folders.count) folders, \(page.photos.count) photos (of \(page.total))")
        return page
    }

    /// Reads a Browse answer. Its `Result` holds a second XML document (DIDL-Lite), escaped inside the first.
    static func parseBrowse(_ data: Data, base: URL) -> BrowsePage? {
        guard let soap = XMLNode.parse(data), let resultNode = soap.first("Result") else { return nil }
        var page = BrowsePage()
        page.returned = Int(soap.first("NumberReturned")?.trimmedText ?? "") ?? 0
        page.total = Int(soap.first("TotalMatches")?.trimmedText ?? "") ?? 0
        let didlText = resultNode.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if didlText.isEmpty { return page }
        guard let didl = XMLNode.parse(didlText) else { return nil }
        for node in didl.first("DIDL-Lite")?.children ?? didl.children {
            switch node.name {
            case "container":
                if let id = node.attr("id") { page.folders.append(id) }
            case "item":
                if let photo = photo(from: node, base: base) { page.photos.append(photo) }
            default: break
            }
        }
        return page
    }

    static func photo(from item: XMLNode, base: URL) -> CameraPhoto? {
        guard let id = item.attr("id") else { return nil }
        let cls = item.child("class")?.trimmedText ?? ""
        var original: CameraPhoto.Rendition?
        var preview: CameraPhoto.Rendition?
        var previewRank = -1
        var thumb: URL?
        var thumbRank = -1
        for res in item.children where res.name == "res" {
            guard let url = URL(string: res.trimmedText, relativeTo: base)?.absoluteURL else { continue }
            let info = res.attr("protocolInfo") ?? ""
            let fields = info.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let mime = fields.count > 2 ? fields[2].lowercased() : ""
            let extra = fields.count > 3 ? fields[3].uppercased() : ""
            let size = res.attr("size").flatMap { Int64($0) }
            let rendition = CameraPhoto.Rendition(url: url, size: size, mime: mime)
            if extra.contains("JPEG_TN") || extra.contains("PNG_TN") {
                if thumbRank < 2 { thumb = url; thumbRank = 2 }
            } else if extra.contains("JPEG_SM") {
                if thumbRank < 1 { thumb = url; thumbRank = 1 }
                if previewRank < 1 { preview = rendition; previewRank = 1 }
            } else if extra.contains("JPEG_MED") {
                if previewRank < 2 { preview = rendition; previewRank = 2 }
            } else if extra.contains("JPEG_LRG") {
                if previewRank < 3 { preview = rendition; previewRank = 3 }
            } else if mime.hasPrefix("image/") {
                original = rendition
            }
        }
        // Only photos: the a7 II's movies, if it ever lists any, are left out.
        guard cls.contains("imageItem") || original != nil || preview != nil else { return nil }
        let title = item.child("title")?.trimmedText ?? id
        let date = item.child("date").flatMap { parseDate($0.trimmedText) }
        return CameraPhoto(id: id, title: title, date: date, dateText: item.child("date")?.trimmedText,
                           original: original, preview: preview, thumbnail: thumb)
    }

    /// Camera dates are local time, usually with no zone ("2026-12-19T10:01:00"); read those in the iPad's zone.
    static func parseDate(_ text: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: text) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: text) { return d }
        }
        return nil
    }

    // MARK: - Downloading

    /// Downloads one photo to a temporary file and checks its size. The caller moves it into place.
    func download(_ rendition: CameraPhoto.Rendition) async throws -> URL {
        var request = URLRequest(url: rendition.url)
        request.timeoutInterval = 60
        let (temp, response) = try await session.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            try? FileManager.default.removeItem(at: temp)
            note("GET \(rendition.url.lastPathComponent) → \(status)")
            throw CameraError.badAnswer("download status \(status)")
        }
        let got = (try? FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? Int64) ?? 0
        if let want = rendition.size, want != got {
            try? FileManager.default.removeItem(at: temp)
            throw CameraError.badAnswer("download was \(got) bytes, expected \(want)")
        }
        guard got > 0 else { throw CameraError.badAnswer("empty download") }
        return temp
    }

    func thumbnailData(_ url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// One photo at screen size, for looking at before choosing. Nil when it didn't come through.
    func screenImage(_ rendition: CameraPhoto.Rendition) async -> CGImage? {
        var request = URLRequest(url: rendition.url)
        request.timeoutInterval = 30        // it may wait behind the grid's thumbnails
        guard let (data, response) = try? await session.data(for: request), !Task.isCancelled,
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400,
            ] as CFDictionary)
        }.value
    }

    /// Tells the camera the session is over, so it can leave sending mode cleanly. Best effort: some modes answer 404.
    func finish() async {
        await transfer("X_TransferEnd", body: "<ErrCode>0</ErrCode>")
    }

    private func transfer(_ action: String, body: String) async {
        guard let url = info?.pushList else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 4
        request.setValue("\"urn:schemas-sony-com:service:XPushList:1#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:\(action) xmlns:u="urn:schemas-sony-com:service:XPushList:1">\(body)</u:\(action)></s:Body></s:Envelope>
        """.utf8)
        let status = ((try? await session.data(for: request))?.1 as? HTTPURLResponse)?.statusCode
        note("\(action) → \(status.map(String.init) ?? "no answer")")
    }

    private func get(_ url: URL) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        return try await session.data(for: request)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - The iPad's own Wi-Fi

    /// The iPad's address on Wi-Fi (en0), such as 192.168.122.10.
    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard String(cString: a.pointee.ifa_name) == "en0", let sa = a.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    /// The camera is the Wi-Fi's router, which on a small network is almost always the .1 address.
    static func wifiRouterGuess() -> String? {
        guard let mine = wifiAddress() else { return nil }
        var parts = mine.split(separator: ".").map(String.init)
        guard parts.count == 4 else { return nil }
        parts[3] = "1"
        return parts.joined(separator: ".")
    }

    /// Asks one address "where is your media server?" over SSDP, sent straight to it (unicast), and returns the
    /// LOCATION it answers with. Multicast would need a special Apple permission; this does not.
    static func ssdpLocation(host: String) async -> String? {
        let request = "M-SEARCH * HTTP/1.1\r\nHOST: \(host):1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\n" +
                      "ST: urn:schemas-upnp-org:device:MediaServer:1\r\n\r\n"
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 1900, using: .udp)
        return await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            let once = Once()
            let finish: (String?) -> Void = { value in
                if once.claim() { connection.cancel(); done.resume(returning: value) }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
                    connection.receiveMessage { data, _, _, _ in
                        let text = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                        let line = text.split(whereSeparator: \.isNewline)
                            .first { $0.lowercased().hasPrefix("location:") }
                        finish(line.map { String($0.dropFirst("location:".count)).trimmingCharacters(in: .whitespaces) })
                    }
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) { finish(nil) }
        }
    }

    private final class Once {
        private var done = false
        private let lock = NSLock()
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }
}
