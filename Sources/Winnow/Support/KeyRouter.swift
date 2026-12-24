import AppKit

/// All culling keys live here, matched by hardware key code so the number row and the
/// numeric keypad behave identically on any keyboard layout.
///
///   1–8        color label (press again to clear)      0 / -      clear label
///   ⌥1–⌥5      star rating                             ⌥0         clear rating
///   ` / X / ⌫  reject                                  F / U      labeled-only / unlabeled-only filter
///   K          keep this shot of a burst, reject the rest (loupe)
///   ⇧X         reject the whole burst (loupe)
///   A          toggle auto-advance after labeling
///   ⇧1–⇧8      filter by one color                     ⇧0         clear filters
///   ← → ↑ ↓    move (⇧ extends selection)              Space / E  loupe ⇄ grid
///   Z          100% zoom                               I          inspector
///   ⌘Z / ⇧⌘Z   undo / redo                             ?          shortcuts
enum KeyRouter {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }
    }

    private static let digitCodes: [UInt16: Int] = [
        29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,      // number row
        82: 0, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9,      // keypad
    ]

    private static func handle(_ e: NSEvent) -> Bool {
        let lib = Library.shared
        guard let window = NSApp.keyWindow, window === MainWindow.window, window.attachedSheet == nil else { return false }
        if let responder = window.firstResponder, responder is NSTextView || responder is NSTextField { return false }
        guard lib.hasPhotos else { return false }

        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.contains(.command) || mods.contains(.control) { return false }       // leave menu shortcuts alone
        let repeating = e.isARepeat
        let loupe = lib.viewMode == .loupe
        let shift = mods == .shift

        // ── numbers: labels, ratings, filters ──────────────────────────────
        if let digit = digitCodes[e.keyCode] {
            guard !repeating else { return true }
            switch mods {
            case []:
                if digit == 0 { lib.setLabel(nil, toggle: false) }
                else if let label = ColorLabel(rawValue: digit) { lib.setLabel(label) }
                else { return false }
            case .option:
                if digit <= 5 { lib.setRating(digit) } else { return false }
            case .shift:
                if digit == 0 { lib.clearFilters() }
                else if let label = ColorLabel(rawValue: digit) { lib.toggleColorFilter(label) }
                else { return false }
            default: return false
            }
            return true
        }

        // ── navigation ─────────────────────────────────────────────────────
        switch e.keyCode {
        case 123: lib.moveCursor(by: -1, extend: shift); return true                  // ←
        case 124: lib.moveCursor(by: 1, extend: shift); return true                   // →
        case 126: loupe ? lib.moveCursor(by: -1) : lib.moveRow(-1, extend: shift); return true   // ↑
        case 125: loupe ? lib.moveCursor(by: 1) : lib.moveRow(1, extend: shift); return true     // ↓
        case 115: lib.jump(toFirst: true, extend: shift); return true                 // Home
        case 119: lib.jump(toFirst: false, extend: shift); return true                // End
        case 116: lib.moveRow(-3, extend: shift); return true                         // Page Up
        case 121: lib.moveRow(3, extend: shift); return true                          // Page Down
        case 49:                                                                      // Space
            guard !repeating else { return true }
            lib.toggleLoupe(); return true
        case 53:                                                                      // Esc
            if lib.zoomed { lib.zoomed = false } else if loupe { lib.showGrid() } else { lib.deselectAll() }
            return true
        case 51, 117:                                                                 // ⌫ / ⌦
            guard !repeating else { return true }
            lib.toggleReject(); return true
        default: break
        }

        // ── letters ────────────────────────────────────────────────────────
        guard mods.isEmpty || shift, let ch = e.charactersIgnoringModifiers?.lowercased(), !repeating else { return false }
        switch ch {
        case "x", "`", "§", "~", "±":
            if shift, loupe, !lib.currentBurst.isEmpty { if let id = lib.cursorID { lib.rejectBurst(id) } }
            else if ch != "~", ch != "±" { lib.toggleReject() }                      // left of 1: ` on US keyboards, § on many others
        case "k": if loupe, let id = lib.cursorID { lib.keepFromBurst(id) }        // only where the burst is in view
        case "f": lib.toggleLabeledOnly()
        case "u": lib.toggleUnlabeledOnly()
        case "a": lib.toggleAdvance()
        case "e": lib.toggleLoupe()
        case "g": lib.showGrid()
        case "z": lib.toggleZoom()
        case "i": UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "inspectorVisible"), forKey: "inspectorVisible")
        case "-", "_": lib.setLabel(nil, toggle: false)
        case "=", "+": Pref.thumbSize += 30
        case "[": Pref.thumbSize -= 30
        case "]": Pref.thumbSize += 30
        case "/", "?": lib.showShortcuts = true
        case "r": lib.revealInFinder()
        default: return false
        }
        return true
    }
}
