import AppKit

/// A key held past the modifiers it went down with keeps repeating without them: let go of ⌘ before C, and C's repeats
/// pick the Crop tool; let go of Shift before Z in ⇧⌘Z, and Redo turns into Undo. So a repeat counts only while its key
/// is held with the modifiers it was pressed with. Pressing the key again starts afresh, and holding a chord unchanged
/// repeats as before.
@MainActor final class HeldKeys {
    static let shared = HeldKeys()
    /// The modifiers each held key went down with.
    private var pressed: [UInt16: NSEvent.ModifierFlags] = [:]
    private var monitor: Any?
    private var observer: NSObjectProtocol?

    init() {}

    /// Starts listening, at launch, before any other key monitor sees a repeat.
    static func install() {
        let keys = shared
        guard keys.monitor == nil else { return }
        keys.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            MainActor.assumeIsolated {
                if event.type == .keyUp { HeldKeys.shared.release(event.keyCode); return event }
                let typing = NSApp.keyWindow?.firstResponder is NSText
                return HeldKeys.shared.admits(event, typing: typing) ? event : nil
            }
        }
        // A key let go while another app is in front never comes up here.
        keys.observer = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HeldKeys.shared.pressed = [:] }
        }
    }

    /// Whether a key press goes on to the app. While typing in a text field, Shift alone changing still repeats, as
    /// macOS has it: holding A while letting go of Shift types AAAaaa.
    func admits(_ event: NSEvent, typing: Bool) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.isARepeat else { pressed[event.keyCode] = flags; return true }
        // A key already held as the app came to the front: nothing to compare with.
        guard let original = pressed[event.keyCode] else { return true }
        if typing, original.subtracting(.shift) == flags.subtracting(.shift) { return true }
        return original == flags
    }

    func release(_ keyCode: UInt16) { pressed[keyCode] = nil }
}
