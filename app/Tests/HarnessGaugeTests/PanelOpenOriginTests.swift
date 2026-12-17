import AppKit
import Testing
@testable import HarnessGauge

/// AC-G14: which opens show the focus ring at once. Only a verified click hides it.
struct PanelOpenOriginTests {
    @Test func aClickIsAPointerOpenWithNoRing() {
        let origin = PanelOpenOrigin.resolve(trigger: .pointer, voiceOverRunning: false)

        #expect(origin == .pointer)
        #expect(!origin.showsFocusRingOnOpen)
    }

    /// A key press, or an accessibility press with no event or a stale one
    /// (Full Keyboard Access, Control-F8, Switch Control), shows the ring.
    @Test func anythingButAClickIsAKeyboardOpenWithTheRing() {
        let origin = PanelOpenOrigin.resolve(trigger: .other, voiceOverRunning: false)

        #expect(origin == .keyboard)
        #expect(origin.showsFocusRingOnOpen)
    }

    /// VoiceOver follows keyboard focus, so its press shows the ring even
    /// when the event it reports is a fresh click on the item.
    @Test(arguments: [PanelOpenOrigin.Trigger.pointer, .other])
    func voiceOverRunningAlwaysShowsTheRing(trigger: PanelOpenOrigin.Trigger) {
        let origin = PanelOpenOrigin.resolve(trigger: trigger, voiceOverRunning: true)

        #expect(origin == .voiceOver)
        #expect(origin.showsFocusRingOnOpen)
    }

    @Test func aFreshMouseEventOnTheItemIsAClick() {
        for type: NSEvent.EventType in [.leftMouseUp, .leftMouseDown, .rightMouseUp, .otherMouseUp] {
            #expect(PanelOpenOrigin.Trigger(eventType: type, onItem: true, age: 0.01) == .pointer)
        }
    }

    /// An accessibility press can run the action while `NSApp.currentEvent`
    /// still holds an earlier click; that click must not hide the ring.
    @Test func aStaleOrForeignMouseEventIsNotAClick() {
        #expect(PanelOpenOrigin.Trigger(eventType: .leftMouseUp, onItem: true, age: 0.5) == .other)
        #expect(PanelOpenOrigin.Trigger(eventType: .leftMouseUp, onItem: true, age: 30) == .other)
        #expect(PanelOpenOrigin.Trigger(eventType: .leftMouseUp, onItem: true, age: -1) == .other)
        #expect(PanelOpenOrigin.Trigger(eventType: .leftMouseUp, onItem: false, age: 0.01) == .other)
    }

    @Test func keyAndMissingEventsAreNotClicks() {
        #expect(PanelOpenOrigin.Trigger(eventType: .keyDown, onItem: true, age: 0.01) == .other)
        #expect(PanelOpenOrigin.Trigger(eventType: .keyUp, onItem: true, age: 0.01) == .other)
        #expect(PanelOpenOrigin.Trigger(eventType: .appKitDefined, onItem: true, age: 0.01) == .other)
        #expect(PanelOpenOrigin.Trigger(eventType: nil, onItem: false, age: .infinity) == .other)
    }

    @Test func tabShiftTabAndBareArrowsAreFocusNavigationKeys() {
        // Tab, Left, Right, Down, Up; arrows carry .function and .numericPad.
        #expect(isFocusNavigationKey(keyCode: 48, modifierFlags: []))
        #expect(isFocusNavigationKey(keyCode: 48, modifierFlags: .shift))
        #expect(isFocusNavigationKey(keyCode: 48, modifierFlags: .capsLock))
        for keyCode: UInt16 in [123, 124, 125, 126] {
            #expect(isFocusNavigationKey(keyCode: keyCode, modifierFlags: []))
            #expect(isFocusNavigationKey(keyCode: keyCode, modifierFlags: [.function, .numericPad]))
        }
    }

    @Test func shortcutsAndOtherKeysAreNotFocusNavigationKeys() {
        for flags: NSEvent.ModifierFlags in [.command, .control, .option, [.shift, .control]] {
            #expect(!isFocusNavigationKey(keyCode: 48, modifierFlags: flags), "Tab with \(flags)")
        }
        for flags: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
            #expect(!isFocusNavigationKey(keyCode: 125, modifierFlags: [.function, .numericPad, flags]), "Down with \(flags)")
        }
        // Esc, Return, Space, "a".
        for keyCode: UInt16 in [53, 36, 49, 0] {
            #expect(!isFocusNavigationKey(keyCode: keyCode, modifierFlags: []))
        }
    }

    // When rows load while the panel is open (AC-G14).

    @Test(arguments: [nil, PanelContent.Focus.refresh])
    func theFirstRowsToArriveTakeFocusFromNowhereOrRefresh(focus: PanelContent.Focus?) {
        // Refresh holds focus when keyboard navigation is on; nil when it is off.
        #expect(PanelContent.focusWhenRowsArrive(previous: nil, first: "claude-fiveHour", focus: focus)
            == .row("claude-fiveHour"))
    }

    @Test func focusOnARowOrLaterRowChangesStaysPut() {
        #expect(PanelContent.focusWhenRowsArrive(previous: nil, first: "claude-fiveHour", focus: .row("codex-weekly")) == nil)
        #expect(PanelContent.focusWhenRowsArrive(previous: "codex-weekly", first: "claude-fiveHour", focus: nil) == nil)
        #expect(PanelContent.focusWhenRowsArrive(previous: "claude-fiveHour", first: nil, focus: .refresh) == nil)
        #expect(PanelContent.focusWhenRowsArrive(previous: nil, first: nil, focus: .refresh) == nil)
    }
}
