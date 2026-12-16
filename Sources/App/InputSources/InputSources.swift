import AppKit
import Carbon

// Input sources beside Korean and English. The Korean/English key goes round some of them (the cycle), and a source can
// have a key of its own that goes there. Either way only the system shortcut switches.

struct InputSourceIdentity: Equatable {
    let id: String
    let language: String
}

func isKorean(_ source: InputSourceIdentity) -> Bool { source.language.hasPrefix("ko") }
func isEnglish(_ source: InputSourceIdentity) -> Bool { source.language.hasPrefix("en") }

// Recently observed sources. Notifications can omit intermediate selections, so this list alone does not establish
// where the native previous-source shortcut goes.
struct SourceHistory {
    private(set) var ids: [String] = []
    private var previousIsKnown = true
    init(_ ids: [String] = []) { self.ids = ids }
    // External selections can change the native previous source without reporting each intermediate selection.
    // Keep recency for cycle/source-key choices, but do not trust it as the shortcut's destination until set up again.
    mutating func invalidatePrevious() { previousIsKnown = false }
    mutating func preparedPrevious() { previousIsKnown = true }
    func previous(of current: String) -> String? { previousIsKnown && ids.first == current && ids.count > 1 ? ids[1] : nil }
    func validatedPrevious(of current: String, system: [String]) -> String? {
        previousIsKnown && system.first == current && system.count > 1 ? system[1] : nil
    }
    mutating func note(_ id: String) {
        ids.removeAll { $0 == id }; ids.insert(id, at: 0)
        if ids.count > 16 { ids.removeLast() }
    }
    // Falls back to the first candidate, in the order macOS lists them.
    func mostRecent(_ candidates: [InputSourceIdentity]) -> InputSourceIdentity? {
        ids.lazy.compactMap { id in candidates.first { $0.id == id } }.first ?? candidates.first
    }
}

// Complete an arrival only after the observed source stays put, checking it again before releasing queued work.
struct SourceArrival {
    enum Outcome { case waiting, arrived, interrupted }
    let target: String
    let origin: String
    var started: TimeInterval = 0
    private(set) var observed: String?
    private(set) var since: TimeInterval = 0
    private(set) var sawTarget = false
    static let settling: TimeInterval = 0.03
    // Switches land within some tens of milliseconds; one that has changed nothing by now was not heard.
    static let patience: TimeInterval = 0.3
    func stalled(at now: TimeInterval) -> Bool {
        !sawTarget && (observed == nil || observed == origin) && now - started >= Self.patience
    }
    mutating func observe(_ id: String?, at now: TimeInterval) {
        if observed != id { observed = id; since = now }
        if id == target { sawTarget = true }
    }
    func settled(_ current: String?, at now: TimeInterval) -> Bool {
        current != nil && current == observed && now - since >= Self.settling
    }
    func outcome(_ current: String?, at now: TimeInterval) -> Outcome {
        guard settled(current, at: now) else { return .waiting }
        if current == target { return .arrived }
        return sawTarget || current != origin ? .interrupted : .waiting
    }
}

// A press discarded after a click/focus change must not release into the newly selected input field. A fresh press
// recovers even when a release was lost while the tap was unavailable.
struct SourceDiscardedKeys {
    private var codes: Set<Int64> = []
    mutating func discard(_ events: [CGEvent]) {
        for event in events {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if event.type == .keyDown { codes.insert(code) }
            else if event.type == .keyUp { codes.remove(code) }
        }
    }
    mutating func consumes(_ event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard codes.contains(code) else { return false }
        if event.type == .keyUp { codes.remove(code); return true }
        guard event.type == .keyDown else { return false }
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { codes.remove(code); return false }
        return true
    }
}

// A busy front app can make a working shortcut look broken, so one failure backs off only briefly. Failures in a row,
// with no arrival in between, back off longer: a shortcut that never switches would lose a press at every retry.
struct NextSourceFailure {
    private(set) var key: String?
    private var retryAt: TimeInterval = 0
    private var count = 0
    private var attempt: Int?
    // `attempt` names the pulse: one that changed nothing in time and then went elsewhere fails once.
    mutating func failed(_ key: String, at now: TimeInterval, attempt: Int? = nil) {
        if let attempt, attempt == self.attempt, key == self.key { return }
        count = key == self.key ? count + 1 : 1
        self.key = key; self.attempt = attempt
        retryAt = now + min(600, 5 * pow(4, Double(count - 1)))
    }
    mutating func clear() { key = nil; retryAt = 0; count = 0; attempt = nil }
    func allows(_ key: String, at now: TimeInterval) -> Bool { self.key != key || now >= retryAt }
}

// macOS ends TextInputSwitcher when memory is short, and the previous-source shortcut that comes next only starts it
// again: that press switches nothing (seen on macOS 26 and 27). The next-source shortcut does not go through it. So it is
// started before a previous-source pulse, which waits for it, and whenever it is found gone, for the presses that reach
// macOS as they are.
struct InputSwitcher {
    // Off in tests, which leave the system's own process alone.
    static var system = true
    // Its launch agent hides this port until the process has checked in.
    var running: () -> Bool = { machServiceExists("com.apple.inputswitcher.running") }
    // The agent's other port is there whenever the agent is. Only on the versions the lost shortcut was seen on: on others
    // the process may come and go by design.
    var present: () -> Bool = {
        system && ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0))
            && machServiceExists("com.apple.inputswitcher.startup")
    }
    var start: () -> Void = {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["kickstart", "gui/\(getuid())/com.apple.TextInputSwitcher"]
        task.standardOutput = FileHandle.nullDevice; task.standardError = FileHandle.nullDevice
        try? task.run()
    }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var pause: (TimeInterval) -> Void = { usleep(useconds_t($0 * 1_000_000)) }
    private(set) var startedAt: TimeInterval?
    // The last start has not been seen running yet.
    private(set) var pending = false
    // Seen gone since it last ran.
    private var gone = false
    // How long after a start the next one waits.
    private(set) var gap = InputSwitcher.rest
    // It is up some 0.1s after its start; a pulse waits no longer than a press held for a moment.
    static let patience: TimeInterval = 0.3, rest: TimeInterval = 10, settled: TimeInterval = 60, longest: TimeInterval = 600
    mutating func wake(waiting: Bool) {
        if running() { pending = false; gone = false; return }
        guard present() else { return }
        let time = now(), age = startedAt.map { time - $0 } ?? .infinity
        // Ended soon after its start, memory is still short and it would only be ended again: each such start waits longer.
        if !pending && !gone { gone = true; gap = age < Self.settled ? min(Self.longest, gap * 4) : Self.rest }
        if pending && age < Self.patience {
            // Still coming up.
            guard waiting else { return }
        } else if age < gap && (pending || !waiting) {
            // One that did not come up is left for a while, so that not every press waits. One that ran is started for a pulse.
            return
        } else {
            if pending { gap = min(Self.longest, gap * 4) }
            start(); startedAt = time; pending = true
        }
        guard waiting, let startedAt else { return }
        while now() - startedAt < Self.patience {
            if running() { pending = false; gone = false; return }
            pause(0.005)
        }
    }
}
func machServiceExists(_ name: String) -> Bool {
    var port = mach_port_t(MACH_PORT_NULL)
    guard bootstrap_look_up(bootstrap_port, name, &port) == KERN_SUCCESS else { return false }
    mach_port_deallocate(mach_task_self_, port)
    return true
}

// With added sources, this app's own selections notify too, so a notification for the source already handled is skipped.
// Sources are noted while they are off as well: the first notification after they turn on is not taken for a repeat.
struct SourceNotifications {
    private(set) var last: String?
    mutating func handles(_ id: String?, addedSources: Bool) -> Bool {
        defer { last = id }
        return !addedSources || id != last
    }
}

// macOS keeps its recent sources in its preferences, naming an input mode, an input method or a keyboard layout.
// An entry that matches no enabled source ends the list, since the entries after it would be out of place.
struct SourceInfo { let id: String; let mode: String?; let bundle: String?; let layout: Bool }
func systemHistory(_ entries: [[String: Any]], sources: [SourceInfo]) -> [String] {
    func letters(_ text: Substring) -> String { text.filter { $0.isLetter || $0.isNumber } }
    var ids: [String] = []
    for entry in entries {
        let bundle = entry["Bundle ID"] as? String
        let match: SourceInfo?
        if let mode = entry["Input Mode"] as? String { match = sources.first { $0.mode == mode && $0.bundle == bundle } }
        else if let name = entry["KeyboardLayout Name"] as? String {
            match = sources.first { $0.layout && $0.id.split(separator: ".").last.map(letters) == letters(Substring(name)) }
        } else { match = sources.first { !$0.layout && $0.mode == nil && $0.bundle == bundle } }
        guard let match else { break }
        ids.append(match.id)
    }
    return ids
}

// What is selected from the background before the system shortcut switches, and whether that can cost the syllable in
// progress. A keyboard layout selected from the background reaches the frontmost app as soon as it looks, dropping an
// input method's composition, while an input method does not reach it at all. So the shortcut alone goes from an input
// method to a layout, which needs that layout as its previous source; it is set up on the way into the input method.
// `next` is where the Korean/English key goes from the target.
struct SwitchPlan: Equatable { var selections: [String]; var risky: Bool }
func switchPlan(current: InputSourceIdentity, target: InputSourceIdentity, next: String?, previous: String?,
                isLayout: (String) -> Bool) -> SwitchPlan {
    // Selected last, it becomes the shortcut's previous source once the switch lands.
    let wanted = next.flatMap { !isLayout(target.id) && isLayout($0) && $0 != current.id ? $0 : nil } ?? current.id
    func plan(_ last: String) -> [String] { previous == target.id && last == current.id ? [] : [target.id, last] }
    func risky(_ ids: [String]) -> Bool { !isLayout(current.id) && ids.contains { $0 != current.id && isLayout($0) } }
    var selections = plan(wanted)
    // Korean keeps its syllable; the layout after the target waits.
    if risky(selections) && isKorean(current) { selections = plan(current.id) }
    return SwitchPlan(selections: selections, risky: risky(selections))
}
// Back to back in one process, the first of two selections can be lost while a third-party input method such as WeChat's
// is current or selected, and the shortcut then goes to an older source. Around one, each selection has its own process.
func involvesThirdParty(_ bundles: [String?]) -> Bool {
    bundles.contains { $0.map { !$0.hasPrefix("com.apple.") } ?? false }
}

// The same process can retain stale TIS state after another app selects a source, so each selection has a process of its
// own, which waits for a byte before touching TIS. All start at once, as starting takes longer than selecting, and are
// told in turn. waitpid avoids Process.waitUntilExit's nested main run loop, and a child has a bounded lifetime.
// The event tap waits meanwhile, so the selections of one switch share `deadline`.
func selectSourcesInHelpers(_ ids: [String], executable: URL? = nil, gap: useconds_t = 0,
                            until deadline: TimeInterval = ProcessInfo.processInfo.systemUptime + 0.75, canContinue: () -> Bool) -> Bool {
    let path = (executable ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/gksdud")).path
    var waiting: [(pid: pid_t, gate: Int32)] = []
    func stop(_ pid: pid_t) { var status: Int32 = 0; kill(pid, SIGKILL); while waitpid(pid, &status, 0) == -1 && errno == EINTR {} }
    // However this ends, no helper is left to select later.
    defer { for helper in waiting { stop(helper.pid); close(helper.gate) } }
    for id in ids {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return false }
        // Above the standard descriptors: an app started without a stdin would get 0, and a descriptor placed onto
        // itself stays closed in the helper.
        let reader = fcntl(ends[0], F_DUPFD_CLOEXEC, 3)
        close(ends[0])
        guard reader >= 0 else { close(ends[1]); return false }
        _ = fcntl(ends[1], F_SETFD, FD_CLOEXEC)
        // A helper that died early must not take the app with it.
        _ = fcntl(ends[1], F_SETNOSIGPIPE, 1)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_adddup2(&actions, reader, STDIN_FILENO)
        let values = [path, "--select-input-source", id]
        var arguments: [UnsafeMutablePointer<CChar>?] = values.map { value in value.withCString { strdup($0) } } + [nil]
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, path, &actions, nil, &arguments, environ) == 0
        posix_spawn_file_actions_destroy(&actions)
        for argument in arguments { free(argument) }
        close(reader)
        guard spawned else { close(ends[1]); return false }
        waiting.append((pid, ends[1]))
    }
    while let helper = waiting.first {
        if gap > 0 && waiting.count < ids.count { usleep(gap) }
        guard canContinue() else { return false }
        waiting.removeFirst()
        var go: UInt8 = 1
        _ = write(helper.gate, &go, 1)
        close(helper.gate)
        var status: Int32 = 0
        while true {
            let result = waitpid(helper.pid, &status, WNOHANG)
            if result == helper.pid { break }
            if result == -1 && errno != EINTR { return false }
            guard ProcessInfo.processInfo.systemUptime < deadline, canContinue() else { stop(helper.pid); return false }
            usleep(1_000)
        }
        guard status == 0 else { return false }
    }
    return canContinue()
}

// The badge of an input source other than Korean or English: its language code of up to three letters, or without one
// its place among the sources, up to 10. Past that the badge stays empty.
func sourceBadgeLabel(_ language: String, position: Int?) -> String {
    let code = language.prefix { $0 != "-" && $0 != "_" }
    if (2...3).contains(code.count) && code.allSatisfy({ $0.isASCII && $0.isLetter }) { return code.uppercased() }
    return position.flatMap { (1...10).contains($0) ? String($0) : nil } ?? ""
}

// Modes with the same name are told apart by their input method's name.
func sourceDisplayTitle(_ name: String, provider: String?) -> String {
    guard let provider, !provider.isEmpty, !name.localizedCaseInsensitiveContains(provider) else { return name }
    return "\(name) · \(provider)"
}

// Korean first, then English, then the rest in the order macOS lists them.
func defaultCycle(_ enabled: [InputSourceIdentity]) -> [String] {
    (enabled.filter(isKorean) + enabled.filter(isEnglish) + enabled.filter { !isKorean($0) && !isEnglish($0) }).map(\.id)
}

// The input menu, and the next-source shortcut that goes round it, lists the sources by the name of their language in the
// system's language, keeping macOS's order within one. Measured on macOS 26 and 27.
func menuOrder(_ sources: [InputSourceIdentity], locale: Locale) -> [String] {
    let names = sources.map { locale.localizedString(forIdentifier: $0.language) ?? $0.language }
    return sources.indices.sorted { a, b in
        let order = names[a].compare(names[b], locale: locale)
        return order == .orderedSame ? a < b : order == .orderedAscending
    }.map { sources[$0].id }
}
func nextInMenu(_ ids: [String], after id: String) -> String? {
    guard ids.count > 1, let index = ids.firstIndex(of: id) else { return nil }
    return ids[(index + 1) % ids.count]
}

// Where the Korean/English key goes round the cycle; nil leaves it to the system shortcut alone. `enabled` are the sources
// in use now, so saved ones that are gone or turned off are skipped.
func cycleTarget(current: InputSourceIdentity, cycle: [String], enabled: [InputSourceIdentity], history: SourceHistory) -> InputSourceIdentity? {
    let members = cycle.compactMap { id in enabled.first { $0.id == id } }
    guard members.count > 1 else { return nil }
    // Another layout of a listed language takes that one's place; from elsewhere the cycle resumes where it was left.
    // Sources that name no language share none.
    let exact = members.firstIndex { $0.id == current.id }
    guard let index = exact ?? members.firstIndex(where: { !current.language.isEmpty && $0.language == current.language })
    else { return history.mostRecent(members) }
    return members[(index + 1) % members.count]
}
// A source's own key goes there, and pressed there again back to the most recent other source when `returns`.
func keySourceTarget(_ id: String, current: InputSourceIdentity, returns: Bool, enabled: [InputSourceIdentity],
                     history: SourceHistory) -> InputSourceIdentity? {
    guard let source = enabled.first(where: { $0.id == id }) else { return nil }
    guard current.id == id else { return source }
    return returns ? history.mostRecent(enabled.filter { $0.id != id }) : nil
}
// Without added sources a command still goes between the most recent Korean and English, as the system shortcut does.
func languageToggleTarget(current: InputSourceIdentity, enabled: [InputSourceIdentity], history: SourceHistory) -> InputSourceIdentity? {
    if isKorean(current) { return history.mostRecent(enabled.filter(isEnglish)) }
    if isEnglish(current) { return history.mostRecent(enabled.filter(isKorean)) }
    return history.mostRecent(enabled.filter { isKorean($0) || isEnglish($0) })
}
