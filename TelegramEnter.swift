import AppKit
import Carbon

// Telegram for macOS checks hasMarkedText() before it gives Return to the input method, so a Hangul
// composition is committed as a newline instead of sending. The tap finishes the composition with an
// arrow key before that Return reaches the app; the arrow commits marked text and leaves it in place.
enum TelegramEnterFix {
    static let bundleIdentifiers: Set<String> = ["ru.keepcoder.Telegram"]

    static func applies(bundleIdentifier: String?, settingEnabled: Bool) -> Bool {
        settingEnabled && bundleIdentifier.map(bundleIdentifiers.contains) == true
    }

    // Plain Return or keypad Enter with an open composition; Shift+Enter stays a newline.
    static func startsPulse(type: CGEventType, code: Int64, flags: CGEventFlags, repeated: Bool, composing: Bool) -> Bool {
        composing && type == .keyDown && !repeated
            && (code == Int64(kVK_Return) || code == Int64(kVK_ANSI_KeypadEnter))
            && flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
    }
}

// Whether the Korean input method probably has a composition open. Only that fact is kept, never text.
// A plain letter starts one, Backspace and forward delete can leave a shorter one, and every other
// plain key (Space, Return, arrows, Escape, punctuation) ends it.
struct HangulCompositionTracker {
    private(set) var composing = false

    mutating func note(type: CGEventType, code: Int64, flags: CGEventFlags, korean: Bool) -> Bool {
        guard type == .keyDown else { return composing }
        let plain = flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        if !korean {
            composing = false
        } else if plain && OptionKeyPolicy.letters.contains(code) {
            composing = true
        } else if plain && (code == Int64(kVK_Delete) || code == Int64(kVK_ForwardDelete)) {
            // Deleting shortens an open composition but does not end it.
        } else {
            composing = false
        }
        return composing
    }

    mutating func reset() { composing = false }
}

// Left commits the marked text; Right then puts the caret back at the composition's end, so Enter still
// breaks the line where the user was. The Return copy follows, marked as ours so the tap passes it through.
func telegramEnterPulse(from event: CGEvent, marker: Int64) -> [CGEvent]? {
    guard let leftDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_LeftArrow), keyDown: true),
          let leftUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_LeftArrow), keyDown: false),
          let rightDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightArrow), keyDown: true),
          let rightUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightArrow), keyDown: false),
          let returnDown = event.copy() else { return nil }
    returnDown.type = .keyDown
    let caps = event.flags.intersection(.maskAlphaShift)
    for pulse in [leftDown, leftUp, rightDown, rightUp, returnDown] {
        pulse.setIntegerValueField(.eventSourceUserData, value: marker)
        pulse.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    }
    for arrow in [leftDown, leftUp, rightDown, rightUp] { arrow.flags = caps }
    return [leftDown, leftUp, rightDown, rightUp, returnDown]
}
