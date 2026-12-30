import AppKit
import Testing
@testable import Compositor

@MainActor
struct HeldKeysTests {
    private func key(_ characters: String, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = [],
                     repeat isRepeat: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                      isARepeat: isRepeat, keyCode: keyCode))
    }

    /// ⌘C held, ⌘ let go first: C keeps repeating without ⌘, and those repeats picked the Crop tool.
    @Test func lettingGoOfCommandFirstDoesNotFireThePlainKey() throws {
        let keys = HeldKeys()
        #expect(keys.admits(try key("c", 8, .command), typing: false))
        #expect(keys.admits(try key("c", 8, .command, repeat: true), typing: false), "a held chord still repeats")
        #expect(!keys.admits(try key("c", 8, repeat: true), typing: false))
        // Pressed again, it's a plain C.
        keys.release(8)
        #expect(keys.admits(try key("c", 8), typing: false))
    }

    /// ⇧⌘Z held, Shift let go first: the repeats would undo what Redo just put back.
    @Test func lettingGoOfOneModifierDoesNotFireTheOtherChord() throws {
        let keys = HeldKeys()
        #expect(keys.admits(try key("z", 6, [.command, .shift]), typing: false))
        #expect(!keys.admits(try key("z", 6, .command, repeat: true), typing: false))
        // Shift pressed again while Z is still down: Redo goes on repeating.
        #expect(keys.admits(try key("z", 6, [.command, .shift], repeat: true), typing: false))
    }

    /// Typing, Shift changing mid-repeat types on, as anywhere in macOS; a shortcut's modifier still doesn't.
    @Test func typingKeepsRepeatingThroughShift() throws {
        let keys = HeldKeys()
        #expect(keys.admits(try key("a", 0, .shift), typing: true))
        #expect(keys.admits(try key("a", 0, repeat: true), typing: true))
        #expect(keys.admits(try key("z", 6, .command), typing: true))
        #expect(!keys.admits(try key("z", 6, repeat: true), typing: true))
    }
}
