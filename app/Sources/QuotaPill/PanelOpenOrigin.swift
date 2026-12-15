import AppKit

/// What opened the panel, which decides whether the focus ring shows at once
/// (AC-G14). macOS convention: a click shows no ring until the keyboard is
/// used; a keyboard or VoiceOver open shows it on the first row.
enum PanelOpenOrigin: Equatable {
    case pointer, keyboard, voiceOver

    /// What triggered the menu bar item's action, as far as the app can tell.
    enum Trigger: Equatable {
        /// A mouse or trackpad click on the item, verified by the event itself.
        case pointer
        /// Anything else: a key press, an accessibility press (Full Keyboard
        /// Access, Control-F8, Switch Control) with no event or a stale one.
        case other
    }

    /// Pure decision from plain values, so tests need no real events. It fails
    /// safe: only a verified click hides the ring, because a hidden ring after
    /// a keyboard open loses the user, while a ring after a click is harmless.
    ///
    /// - VoiceOver running always wins: VoiceOver follows keyboard focus, so the
    ///   ring marks where its cursor is, whatever triggered the press.
    /// - A click is a pointer open, with or without keyboard navigation turned
    ///   on: macOS shows no ring after a click until Tab or an arrow key.
    /// - Anything else is a keyboard open.
    static func resolve(trigger: Trigger, voiceOverRunning: Bool) -> PanelOpenOrigin {
        if voiceOverRunning { return .voiceOver }
        return trigger == .pointer ? .pointer : .keyboard
    }

    /// Whether the first row shows the focus ring as soon as the panel opens.
    var showsFocusRingOnOpen: Bool { self != .pointer }
}

extension PanelOpenOrigin.Trigger {
    /// How old a click may be and still be the one that ran the item's action.
    /// The action runs while AppKit dispatches the mouse-up, so a real click is
    /// milliseconds old; an accessibility press can leave an older click behind
    /// in `NSApp.currentEvent`.
    static let freshness: TimeInterval = 0.5

    /// - Parameters:
    ///   - eventType: The type of `NSApp.currentEvent`, nil when there is none.
    ///   - onItem: Whether that event's window is the item's window.
    ///   - age: Seconds between that event and now.
    init(eventType: NSEvent.EventType?, onItem: Bool, age: TimeInterval) {
        let mouse: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
        guard let eventType, mouse.contains(eventType), onItem, age >= 0, age < Self.freshness else {
            self = .other
            return
        }
        self = .pointer
    }
}

extension PanelOpenOrigin {
    /// Reads the live system state for the item's current action. The thin
    /// AppKit layer around `resolve`.
    @MainActor
    static func current(item: NSView) -> PanelOpenOrigin {
        let event = NSApp.currentEvent
        let trigger = Trigger(
            eventType: event?.type,
            onItem: event?.window != nil && event?.window === item.window,
            age: event.map { ProcessInfo.processInfo.systemUptime - $0.timestamp } ?? .infinity
        )
        return resolve(trigger: trigger, voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
    }
}

/// Keys that move focus between the panel's controls: Tab, Shift-Tab and the
/// arrow keys, without Command, Control or Option (those are shortcuts, not
/// focus moves). The first one after a pointer open only shows the ring on
/// the row that already has focus.
func isFocusNavigationKey(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
    // kVK_Tab, and kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow.
    let tab: UInt16 = 48
    let arrows: Set<UInt16> = [123, 124, 125, 126]
    // Arrow keys carry .function and .numericPad; Caps Lock changes nothing.
    let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
        .subtracting([.function, .numericPad, .capsLock])
    if keyCode == tab { return flags.isEmpty || flags == .shift }
    return arrows.contains(keyCode) && flags.isEmpty
}
