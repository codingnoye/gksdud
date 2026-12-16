import AppKit
import Carbon

#if TESTS
func runLabTests() {
    func key(_ code: Int, flags: CGEventFlags = [], down: Bool = true, repeated: Bool = false) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = flags; event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
        return event
    }
    let marker: Int64 = 77
    var enter = TelegramEnter()
    func type(_ code: Int, korean: Bool = true, flags: CGEventFlags = []) -> Bool {
        enter.handle(key(code, flags: flags), korean: korean, marker: marker) == nil && enter.composing
    }
    precondition(enter.handle(key(kVK_Return), korean: true, marker: marker) == nil, "Nothing open, Return goes on")
    precondition(type(kVK_ANSI_R) && type(kVK_ANSI_K, flags: .maskShift), "A letter opens one, Shift keeps it")
    precondition(!type(kVK_Space) && type(kVK_ANSI_R) && type(kVK_Delete) && type(kVK_ForwardDelete), "Space ends it, deleting keeps it")
    precondition(!type(kVK_Delete, flags: .maskCommand) && type(kVK_ANSI_R) && !type(kVK_RightArrow), "Command or an arrow ends it")
    precondition(type(kVK_ANSI_R) && !type(kVK_ANSI_R, korean: false), "English has none")
    for (flags, repeated) in [(CGEventFlags.maskShift, false), (.maskCommand, false), (.maskAlternate, false), ([], true)] {
        _ = type(kVK_ANSI_R)
        precondition(enter.handle(key(kVK_Return, flags: flags, repeated: repeated), korean: true, marker: marker) == nil,
                     "Shift+Return is a newline, other combinations and repeats go on")
    }
    _ = type(kVK_ANSI_R)
    let caps = key(kVK_ANSI_KeypadEnter, flags: .maskAlphaShift)
    guard let pulse = enter.handle(caps, korean: true, marker: marker) else { preconditionFailure("Return with a composition") }
    precondition(!enter.composing)
    precondition(pulse.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp, .keyDown]
        && pulse.map { Int($0.getIntegerValueField(.keyboardEventKeycode)) } == [kVK_LeftArrow, kVK_LeftArrow, kVK_RightArrow, kVK_RightArrow, kVK_ANSI_KeypadEnter]
        && pulse.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == marker && $0.flags.contains(.maskAlphaShift) },
        "Left and Right commit it, then the Return itself, all marked as posted here")
    _ = type(kVK_ANSI_R); enter.reset()
    precondition(!enter.composing)
    print("PASS: Telegram's Return with a Hangul composition, the composition kept by its keys only")
}
#endif
