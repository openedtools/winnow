import Foundation

/// UserDefaults-backed preferences. SwiftUI views bind the same keys with @AppStorage.
enum Pref {
    static let defaults = UserDefaults.standard

    static func register() {
        defaults.register(defaults: [
            "writeSidecars": true,
            "advanceAfterLabel": true,
            "includeSubfolders": false,
            "thumbSize": 200.0,
            "inspectorVisible": false,
            "sidebarVisible": true,
            "darkAppearance": true,
        ])
    }

    static var writeSidecars: Bool { defaults.bool(forKey: "writeSidecars") }
    static var advanceAfterLabel: Bool {
        get { defaults.bool(forKey: "advanceAfterLabel") }
        set { defaults.set(newValue, forKey: "advanceAfterLabel") }
    }
    static var includeSubfolders: Bool {
        get { defaults.bool(forKey: "includeSubfolders") }
        set { defaults.set(newValue, forKey: "includeSubfolders") }
    }
    static var darkAppearance: Bool { defaults.bool(forKey: "darkAppearance") }

    static var thumbSize: Double {
        get { defaults.double(forKey: "thumbSize") }
        set { defaults.set(min(420, max(110, newValue)), forKey: "thumbSize") }
    }
}

/// Recently opened folders (plain paths — Winnow is not sandboxed).
enum Recents {
    private static let key = "recentFolders"

    static var all: [URL] {
        (Pref.defaults.stringArray(forKey: key) ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func add(_ url: URL) {
        var paths = Pref.defaults.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        Pref.defaults.set(Array(paths.prefix(10)), forKey: key)
    }

    static func clear() { Pref.defaults.removeObject(forKey: key) }
}
