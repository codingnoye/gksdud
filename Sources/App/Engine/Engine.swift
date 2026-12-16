import AppKit
import Carbon

let srcKey = "HIDKeyboardModifierMappingSrc"
let dstKey = "HIDKeyboardModifierMappingDst"
let f19: UInt64 = 0x70000006e
struct TargetKey {
    let name: String
    let usage: UInt64
    let keyCode: Int
}
let targets = zip(13...20, [105, 107, 113, 106, 64, 79, 80, 90]).map {
    TargetKey(name: "F\($0.0)", usage: 0x700000068 + UInt64($0.0 - 13), keyCode: $0.1)
}
// macOS's input source shortcuts never fire on F20, so the Korean/English key's F-key is one of the others.
let switchTargets = targets.filter { $0.name != "F20" }
let sources: [UInt64] = [0x7000000e7, 0x7000000e6, 0x700000039, 0x7000000e4]
let sourceNames = ["우측 Command ⌘", "우측 Option ⌥", "Caps Lock ⇪", "우측 Control ⌃"]
// Space combinations are caught by the event tap, not mapped in HID, so they apply to every keyboard.
// Their IDs only name them in saved settings and are never written to HID.
let spaceCombos: [UInt64] = [0xffff00000001, 0xffff00000002, 0xffff00000003, 0xffff00000004]
let spaceComboNames = ["Ctrl ⌃ + Space ␣", "Cmd ⌘ + Space ␣", "Opt ⌥ + Space ␣", "Shift ⇧ + Space ␣"]
let spaceComboModifiers: [CGEventFlags] = [.maskControl, .maskCommand, .maskAlternate, .maskShift]
// Every key the global choice offers, in menu order.
let hangulKeys = sources + spaceCombos, hangulKeyNames = sourceNames + spaceComboNames
func sourceName(_ key: UInt64) -> String { hangulKeys.firstIndex(of: key).map { hangulKeyNames[$0] } ?? "알 수 없는 키" }
let accessibilityHint = "일반 탭의 접근성 권한 허용 버튼으로 권한을 허용해주세요."
typealias Mapping = [String: NSNumber]

// Several keys are saved comma-separated, so a single key saved by an older version reads unchanged.
func encodeSources(_ keys: [UInt64]) -> String { keys.map(String.init).joined(separator: ",") }
func decodeSources(_ value: String?) -> [UInt64] { (value ?? "").split(separator: ",").compactMap { UInt64($0) } }
// A saved choice keeps only keys the menu offers, in menu order; nothing left means no choice.
func selectable(_ keys: [UInt64], from options: [UInt64] = sources) -> [UInt64]? {
    let valid = options.filter(keys.contains)
    return valid.isEmpty ? nil : valid
}
// Space with exactly one modifier, from either side of the keyboard.
func spaceCombo(flags: CGEventFlags) -> UInt64? {
    spaceComboModifiers.firstIndex(of: flags.intersection(CGEventFlags(spaceComboModifiers))).map { spaceCombos[$0] }
}

// A failed readback may have written the pending target, so it is ours as well.
func owns(_ record: [String: String]?, _ mapping: Mapping) -> Bool {
    guard let record, let source = mapping[srcKey]?.uint64Value, let target = mapping[dstKey]?.uint64Value else { return false }
    return decodeSources(record["source"]).contains(source)
        && ([record["target"], record["pendingTarget"]].contains(String(target))
            || (extraTargets(record["extraTarget"]) + extraTargets(record["pendingExtraTarget"])).contains(target))
}

func targetConflict(_ mappings: [Mapping], sources: [UInt64], target: UInt64, owned: [String: String]?) -> Bool {
    mappings.contains { mapping in
        !sources.contains(mapping[srcKey]?.uint64Value ?? 0) && mapping[dstKey]?.uint64Value == target && !owns(owned, mapping)
    }
}

// Only remove our own destination; preserve unrelated mappings and later edits.
func merged(_ current: [Mapping], source: UInt64, previous: UInt64?, original: NSNumber?, target: UInt64 = f19, previousTarget: UInt64 = f19) -> [Mapping] {
    var result = current
    if let previous, previous != source {
        let owned = result.contains { $0[srcKey]?.uint64Value == previous && $0[dstKey]?.uint64Value == previousTarget }
        if owned {
            result.removeAll { $0[srcKey]?.uint64Value == previous }
            if let original { result.append([srcKey: NSNumber(value: previous), dstKey: original]) }
        }
    }
    result.removeAll { $0[srcKey]?.uint64Value == source }
    result.append([srcKey: NSNumber(value: source), dstKey: NSNumber(value: target)])
    return result
}

struct ShortcutPreferences {
    var read: () -> [String: Any]
    var write: ([String: Any]) throws -> Void
    var activate: () throws -> Void

    static let system = ShortcutPreferences(read: {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any] ?? [:]
    }, write: { keys in
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesSetAppValue("AppleSymbolicHotKeys" as CFString, keys as CFDictionary, domain)
        guard CFPreferencesAppSynchronize(domain) else {
            throw NSError(domain: "gksdud", code: 1, userInfo: [NSLocalizedDescriptionKey: "입력 소스 단축키를 저장하지 못했습니다."])
        }
    }, activate: {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        // Apply session shortcuts without reapplying physical-device preferences,
        // which can overwrite another app's per-device mouse acceleration settings.
        process.arguments = ["-u", "-virtualSession"]
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "gksdud", code: 2, userInfo: [NSLocalizedDescriptionKey: "단축키 활성화에 실패했습니다. 다시 시도해주세요."])
        }
    })
}

// Whether the Mac input menu shows in the menu bar; nil is macOS's default.
struct InputMenuPreference {
    var read: () -> CFPropertyList?
    var write: (CFPropertyList?) throws -> Void

    static let system = InputMenuPreference(read: {
        let domain = "com.apple.TextInputMenu" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue("visible" as CFString, domain)
    }, write: { value in
        let domain = "com.apple.TextInputMenu" as CFString
        CFPreferencesSetAppValue("visible" as CFString, value, domain)
        guard CFPreferencesAppSynchronize(domain) else {
            throw NSError(domain: "gksdud", code: 10, userInfo: [NSLocalizedDescriptionKey: "기본 입력기 메뉴 표시 설정을 저장하지 못했습니다."])
        }
        // This system agent is KeepAlive-managed by launchd; restart only it to reload preferences.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["TextInputMenuAgent"]
        process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            throw NSError(domain: "gksdud", code: 11, userInfo: [NSLocalizedDescriptionKey: "기본 입력기 메뉴를 새로 고치지 못했습니다."])
        }
    })
}

final class Engine {
    let defaults: UserDefaults
    let keyboards: KeyboardManager
    let shortcutPreferences: ShortcutPreferences
    let inputMenu: InputMenuPreference
    private var settingsUpdateDepth = 0
    var isUpdatingSettings: Bool { settingsUpdateDepth > 0 }
    init(defaults: UserDefaults = .standard, discover: @escaping () throws -> [KeyboardDevice] = HIDKeyboardDevice.discover,
         shortcutPreferences: ShortcutPreferences = .system, inputMenu: InputMenuPreference = .system) {
        self.defaults = defaults
        self.shortcutPreferences = shortcutPreferences
        self.inputMenu = inputMenu
        keyboards = KeyboardManager(defaults: defaults, discover: discover)
    }
    var defaultSources: [UInt64] {
        get { selectable(decodeSources(defaults.string(forKey: "source")), from: hangulKeys) ?? [sources[0]] }
        set { defaults.set(encodeSources(newValue), forKey: "source") }
    }
    // Keyboards map only the single keys, so a keyboard's Default follows just these.
    var mappedSources: [UInt64] { selectable(defaultSources) ?? [] }
    var chosenCombos: [UInt64] { combos(sender: nil) }
    // The combinations for a key from the keyboard `sender` names, which can have keys of its own.
    func combos(sender: UInt64?) -> [UInt64] { active && !paused ? keyboards.combos(sender: sender, default: defaultSources) : [] }
    // Whether a Korean/English key, Default's or a keyboard's own, is `key`.
    func switches(_ key: UInt64) -> Bool { defaultSources.contains(key) || keyboards.maps(key, default: defaultSources) }
    // On, a Space after other keys typed under the same Shift is typed. Off, Shift + Space always switches.
    var shiftSpaceGuard: Bool {
        get { defaults.object(forKey: "shiftSpaceGuard") == nil || defaults.bool(forKey: "shiftSpaceGuard") }
        set { defaults.set(newValue, forKey: "shiftSpaceGuard") }
    }
    var usesShiftSpace: Bool { switches(spaceCombos[3]) || usedSourceKeys.values.contains(spaceCombos[3]) }
    var active: Bool { defaults.object(forKey: "active") == nil || defaults.bool(forKey: "active") }
    // Off for a while from the command line, such as while another app is in front: keyboards keep their own keys and the
    // tap stops, but the shortcut and the input menu stay, so it turns back on at once. Not saved; turning activation on ends it.
    var paused = false
    var longPressCapsLock: Bool { defaults.bool(forKey: "longPressCapsLock") }
    var preserveCapsLock: Bool { defaults.object(forKey: "preserveCapsLock") == nil || defaults.bool(forKey: "preserveCapsLock") }
    // The saved choice waits while Caps Lock is a Korean/English key, however that key was saved.
    var koreanCapsLock: Bool { defaults.bool(forKey: "koreanCapsLock") && !capsLockSwitches() }
    var escapeToEnglish: Bool { defaults.bool(forKey: "escapeToEnglish") }
    var swapBackquote: Bool { defaults.bool(forKey: "swapBackquote") }
    var universalControlCompat: Bool { defaults.bool(forKey: "universalControlCompat") }
    // Command alone from a remote desktop keyboard is the Korean/English key.
    var remoteCommand: Bool { defaults.bool(forKey: "remoteCommand") }
    var syncMode: SyncMode { defaults.string(forKey: "sync").flatMap(SyncMode.init) ?? .off }
    var telegramEnter: Bool { defaults.bool(forKey: "telegramEnter") }
    // A Caps Lock chosen as a Korean/English key reaches macOS as the reserved F-key, never as Caps Lock; so does a source's key.
    // `fallback` checks default keys before they are saved.
    func capsLockSwitches(_ fallback: [UInt64]? = nil) -> Bool {
        keyboards.maps(sources[2], default: fallback ?? defaultSources) || usedSourceKeys.values.contains(sources[2])
    }
    // Input sources beside Korean and English: the Korean/English key goes round some of them, and a source can have a key
    // of its own. Off, nothing changes.
    var addedSourcesEnabled: Bool { defaults.bool(forKey: "addedSources") }
    var addedSourcesCompatible: Bool { defaults.bool(forKey: "addedSourcesCompatibility") }
    // Saved once edited; until then every input source macOS offers. Sources turned off keep their place.
    var cycleSources: [String]? {
        get { defaults.stringArray(forKey: "cycleSources") }
        set { defaults.set(newValue, forKey: "cycleSources") }
    }
    // Sources this app leaves alone: out of the cycle, without their keys, and never a way back.
    var disabledSources: Set<String> {
        get { Set(defaults.stringArray(forKey: "disabledSources") ?? []) }
        set { defaults.set(newValue.isEmpty ? nil : newValue.sorted(), forKey: "disabledSources") }
    }
    // A key of a source's own, at most one source per key.
    var sourceKeys: [String: UInt64] {
        get {
            (defaults.dictionary(forKey: "sourceKeys") as? [String: NSNumber] ?? [:])
                .compactMapValues { hangulKeys.contains($0.uint64Value) ? $0.uint64Value : nil }
        }
        set { defaults.set(newValue.isEmpty ? nil : newValue.mapValues { NSNumber(value: $0) }, forKey: "sourceKeys") }
    }
    func setSourceKey(_ key: UInt64?, for id: String) {
        let old = sourceKeys
        var keys = old.filter { $0.key != id && $0.value != key }
        if let key { keys[id] = key }
        sourceKeys = keys
        // A source that loses its key starts over on an automatic F-key when it gets one again.
        let dropped = Set(old.keys).subtracting(keys.keys)
        if !dropped.isEmpty { manualInternalKeys = manualInternalKeys.filter { !dropped.contains($0.key) } }
    }
    // F-keys chosen by hand for sources' keys, by name; the others are assigned automatically.
    var manualInternalKeys: [String: String] {
        get { defaults.dictionary(forKey: "sourceInternalKeys") as? [String: String] ?? [:] }
        set { defaults.set(newValue.isEmpty ? nil : newValue, forKey: "sourceInternalKeys") }
    }
    // nil goes back to automatic. A key chosen for another source moves here, and that one goes back to automatic.
    func setInternalKey(_ name: String?, for id: String) {
        var manual = manualInternalKeys.filter { $0.key != id && $0.value != name }
        if let name { manual[id] = name }
        manualInternalKeys = manual
    }
    // Pressed again in its source, a source's key goes back to the source before it. Off until chosen.
    var sourceKeyReturns: Bool { defaults.bool(forKey: "sourceKeyReturns") }
    // The input sources macOS offers, set by the app; nil counts every saved one. A source removed in System Settings keeps
    // its settings for when it comes back, but its key goes back to the keyboard meanwhile.
    var availableSources: () -> Set<String>? = { nil }
    // The keys of the sources turned on that macOS offers.
    var usedSourceKeys: [String: UInt64] {
        guard addedSourcesEnabled else { return [:] }
        let disabled = disabledSources, available = availableSources()
        return sourceKeys.filter { !disabled.contains($0.key) && available?.contains($0.key) != false }
    }
    // Each single key's own F-key, so the tap tells them from the Korean/English key and each other. The tap takes every
    // press of them, so they are ones no system shortcut uses on their own while there are enough.
    // One chosen by hand comes first, unless it is the Korean/English key's own.
    var sourceKeyTargets: [UInt64: TargetKey] { internalKeys().mapValues(\.target) }
    // `ignoring` shows where a source's key would go back to automatically.
    func internalKeys(ignoring: String? = nil) -> [UInt64: (target: TargetKey, automatic: Bool)] {
        let used = usedSourceKeys, manual = manualInternalKeys.filter { $0.key != ignoring }
        var result: [UInt64: (target: TargetKey, automatic: Bool)] = [:]
        for key in sources where used.values.contains(key) {
            guard let id = used.first(where: { $0.value == key })?.key, let name = manual[id],
                  let chosen = targets.first(where: { $0.name == name }), chosen.name != target.name else { continue }
            result[key] = (chosen, false)
        }
        let taken = Set(result.values.map(\.target.name) + [nextTarget?.name].compactMap { $0 }), foreign = keyboards.result.foreignTargets
        let order = [18, 17, 16, 20, 19, 15, 14, 13].map { targets[$0 - 13] }.filter { $0.name != target.name && !taken.contains($0.name) }
        // F-keys a system shortcut or another mapping uses come last.
        let free = order.filter { !systemFKeys.contains($0.keyCode) && !foreign.contains($0.usage) }
            + order.filter { systemFKeys.contains($0.keyCode) || foreign.contains($0.usage) }
        for (key, target) in zip(sources.filter { used.values.contains($0) && result[$0] == nil }, free) { result[key] = (target, true) }
        return result
    }
    // The F-key a source's key goes to, nil without a single key in use.
    func internalKey(for id: String) -> (target: TargetKey, automatic: Bool)? { usedSourceKeys[id].flatMap { internalKeys()[$0] } }
    // Read when settings change, not on every key.
    private(set) var systemFKeys: Set<Int> = []
    func refreshSystemFKeys() {
        systemFKeys = Set(systemShortcutKeys().filter { [0, Int(CGEventFlags.maskSecondaryFn.rawValue)].contains($0.modifiers) }.map(\.keyCode))
    }
    // Keys of the enabled system shortcuts, except the one this app manages.
    func systemShortcutKeys() -> [(keyCode: Int, modifiers: Int)] {
        shortcutPreferences.read().compactMap { id, raw in
            guard id != "60", id != "61" || !defaults.bool(forKey: "nextShortcutBackedUp"), let entry = raw as? [String: Any],
                  (entry["enabled"] as? NSNumber)?.boolValue == true,
                  let value = entry["value"] as? [String: Any], let parameters = value["parameters"] as? [NSNumber], parameters.count == 3 else { return nil }
            return (parameters[1].intValue, parameters[2].intValue)
        }
    }
    // Whether a system shortcut is the same Space combination, such as Spotlight's ⌘ + Space.
    func systemShortcutUses(_ key: UInt64) -> Bool {
        spaceCombos.contains(key)
            && systemShortcutKeys().contains { $0.keyCode == kVK_Space && spaceCombo(flags: CGEventFlags(rawValue: UInt64($0.modifiers))) == key }
    }
    var accessibilityTrusted: () -> Bool = { AXIsProcessTrusted() }
    // While the screen is locked or another user's session is in front, keyboards keep their own keys: no key press
    // reaches the tap there, so a mapped Caps Lock could not even turn uppercase off. The app sets this at launch.
    var sessionAway: () -> Bool = { false }
    // Mapped like a Korean/English key, but only while the tap can act on them. Space combinations stay in the tap.
    var sourceKeyMappings: [ExtraKey] {
        guard active, accessibilityTrusted() else { return [] }
        return sourceKeyTargets.map { ExtraKey(source: $0.key, target: $0.value.usage) }.sorted { $0.target < $1.target }
    }
    // Whether another mapping already changes `key` on a keyboard the sources' keys would apply to.
    func sourceKeyConflict(_ key: UInt64) -> Bool {
        let ours = Set(sourceKeyTargets.values.map(\.usage))
        return services().filter { keyboards.isSelected($0) }.contains { service in
            mappings(service).contains { $0[srcKey]?.uint64Value == key && !ours.contains($0[dstKey]?.uint64Value ?? 0) && !owns(records[id(service)], $0) }
        }
    }
    // Sources' keys that are Korean/English keys too, saved or about to be; such a key stays a Korean/English key.
    func sourceKeysAmongHangulKeys(_ fallback: [UInt64]? = nil) -> [String: UInt64] {
        usedSourceKeys.filter { (fallback ?? defaultSources).contains($0.value) || keyboards.maps($0.value, default: fallback ?? defaultSources) }
    }
    // Saved settings of the earlier cycle-or-separate choice become the same behavior here: separate kept Korean and English
    // on the Korean/English key and gave one more source a key that goes there and back.
    func migrateAddedSources(enabled: [InputSourceIdentity], history: SourceHistory = SourceHistory([])) {
        guard let mode = defaults.object(forKey: "addedSourceMode") as? NSNumber else { return }
        if mode.intValue == 1 {
            // Separate went between the most recent Korean and English sources; another layout of either language still counts as it.
            cycleSources = [history.mostRecent(enabled.filter(isKorean)), history.mostRecent(enabled.filter(isEnglish))].compactMap { $0?.id }
            if let id = defaults.string(forKey: "separateSource"), let key = (defaults.object(forKey: "separateKey") as? NSNumber)?.uint64Value,
               hangulKeys.contains(key) { setSourceKey(key, for: id) }
            // The separate key went there and back.
            defaults.set(true, forKey: "sourceKeyReturns")
        }
        for key in ["addedSourceMode", "separateSource", "separateKey"] { defaults.removeObject(forKey: key) }
    }
    var testInputText: String {
        get { defaults.string(forKey: "testInputText") ?? "한dud한dud한dud한dud" }
        set { defaults.set(newValue, forKey: "testInputText") }
    }
    var target: TargetKey { switchTargets.first { $0.name == defaults.string(forKey: "target") } ?? targets[6] }
    var records: [String: [String: String]] {
        get { keyboards.records }
        set { keyboards.records = newValue }
    }
    func services() -> [KeyboardDevice] { (try? keyboards.snapshot()) ?? [] }
    func mappings(_ service: KeyboardDevice) -> [Mapping] { (try? service.readMappings()) ?? [] }
    func id(_ service: KeyboardDevice) -> String { service.registryID }
    // `only` limits the check to the keyboards a settings change affects.
    private func selected(_ fallback: [UInt64], only: Set<String>?) -> [(KeyboardDevice, [UInt64])] {
        services().filter { keyboards.isSelected($0) && only?.contains($0.identity.key) != false }
            .map { ($0, keyboards.sources(for: $0, default: fallback)) }
    }
    // Returns the first key that another mapping already uses.
    func conflict(_ fallback: [UInt64], target: TargetKey, only: Set<String>? = nil) -> UInt64? {
        for (service, keys) in selected(fallback, only: only) {
            let managed = records[id(service)]
            let used = mappings(service).filter { $0[dstKey]?.uint64Value != target.usage && !owns(managed, $0) }.compactMap { $0[srcKey]?.uint64Value }
            if let key = keys.first(where: used.contains) { return key }
        }
        return nil
    }
    func targetInUse(_ fallback: [UInt64], target: TargetKey, only: Set<String>? = nil) -> Bool {
        selected(fallback, only: only).contains { service, keys in
            targetConflict(mappings(service), sources: keys, target: target.usage, owned: records[id(service)])
        }
    }
    static func ownsShortcut(_ raw: Any?, keyCode: Int) -> Bool {
        guard let entry = raw as? [String: Any], (entry["enabled"] as? NSNumber)?.boolValue == true,
              let value = entry["value"] as? [String: Any], value["type"] as? String == "standard",
              let parameters = value["parameters"] as? [NSNumber], parameters.count == 3 else { return false }
        // macOS can add the function-key identity flag when saving an unmodified F key.
        // Do not ignore actual modifiers such as Command, Control, Option, or Shift.
        return parameters[0].intValue == 65535 && parameters[1].intValue == keyCode
            && [0, Int(CGEventFlags.maskSecondaryFn.rawValue)].contains(parameters[2].intValue)
    }
    var managedShortcutKeyCode: Int {
        (defaults.object(forKey: "managedShortcutKeyCode") as? NSNumber)?.intValue ?? target.keyCode
    }
    static func sameShortcut(_ lhs: Any?, _ rhs: Any?) -> Bool {
        if lhs == nil && rhs == nil { return true }
        guard let lhs = lhs as? [String: Any], let rhs = rhs as? [String: Any] else { return false }
        if NSDictionary(dictionary: lhs).isEqual(to: rhs) { return true }
        return targets.contains { ownsShortcut(lhs, keyCode: $0.keyCode) && ownsShortcut(rhs, keyCode: $0.keyCode) }
    }
    func shortcut(target: TargetKey) throws {
        settingsUpdateDepth += 1
        defer { settingsUpdateDepth -= 1 }
        var keys = shortcutPreferences.read()
        for (id, raw) in keys where id != "60" && (id != "61" || !defaults.bool(forKey: "nextShortcutBackedUp")) {
            guard let entry = raw as? [String: Any], (entry["enabled"] as? NSNumber)?.boolValue == true,
                  let value = entry["value"] as? [String: Any], let params = value["parameters"] as? [NSNumber], params.count == 3 else { continue }
            if params[1].intValue == target.keyCode && params[2].intValue == 0 {
                throw NSError(domain: "asd", code: 5, userInfo: [NSLocalizedDescriptionKey: "\(target.name)은 다른 시스템 단축키에서 사용 중입니다. 다른 대상 키를 선택하세요."])
            }
        }
        if !defaults.bool(forKey: "shortcutBackedUp") || !Self.ownsShortcut(keys["60"], keyCode: managedShortcutKeyCode) {
            // A user edit/removal becomes the new baseline before we apply again.
            // set(nil) also clears a stale backup when the entry was removed entirely.
            defaults.set(keys["60"], forKey: "originalShortcut")
            defaults.set(true, forKey: "shortcutBackedUp")
        }
        defaults.removeObject(forKey: "shortcutRestorePending")
        keys["60"] = ["enabled": true, "value": ["type": "standard", "parameters": [65535, target.keyCode, 0]]] as [String: Any]
        defaults.set(target.keyCode, forKey: "managedShortcutKeyCode")
        try shortcutPreferences.write(keys)
        try shortcutPreferences.activate()
    }
    func apply(sources: [UInt64], target: TargetKey) throws -> Int {
        settingsUpdateDepth += 1
        defer { settingsUpdateDepth -= 1 }
        try shortcut(target: target)
        refreshSystemFKeys()
        defaultSources = sources
        defaults.set(target.name, forKey: "target")
        defaults.set(true, forKey: "active")
        let count = try reconcile()
        try updateSystemInputMenu()
        try updateNextShortcut()
        return count
    }
    func setSystemInputMenu(_ value: CFPropertyList?) throws {
        settingsUpdateDepth += 1
        defer { settingsUpdateDepth -= 1 }
        try inputMenu.write(value)
    }
    // The Mac input menu stays when this app's icon is off, or when the icon does not replace it.
    var replacesInputMenu: Bool { defaults.object(forKey: "replaceInputMenu") == nil || defaults.bool(forKey: "replaceInputMenu") }
    var showsSystemInputMenu: Bool { defaults.bool(forKey: "hidden") || !replacesInputMenu }
    // Hides the Mac input menu only while this app's icon replaces it. Otherwise the menu is the user's own setting:
    // the one from before this app hid it, and later whatever they choose in System Settings.
    func updateSystemInputMenu() throws {
        guard !showsSystemInputMenu else { try restoreSystemInputMenu(); return }
        let current = inputMenu.read()
        if !defaults.bool(forKey: "inputMenuBackedUp") {
            if let current { defaults.set(current, forKey: "originalInputMenu") }
            defaults.set(true, forKey: "inputMenuBackedUp")
        }
        if (current as? NSNumber)?.boolValue != false { try setSystemInputMenu(kCFBooleanFalse) }
    }
    func restoreSystemInputMenu() throws {
        guard defaults.bool(forKey: "inputMenuBackedUp") else { return }
        try setSystemInputMenu(defaults.object(forKey: "originalInputMenu") as CFPropertyList?)
        defaults.removeObject(forKey: "originalInputMenu")
        defaults.removeObject(forKey: "inputMenuBackedUp")
    }
    func reconcile() throws -> Int {
        let away = sessionAway() || paused, extras = sourceKeyMappings
        var result = keyboards.reconcile(sources: defaultSources, target: target.usage, active: active, away: away, extras: extras)
        // An automatic F-key that turns out to be another mapping's moves to a free one at once.
        if !result.blockedTargets.isEmpty, sourceKeyMappings != extras {
            result = keyboards.reconcile(sources: defaultSources, target: target.usage, active: active, away: away, extras: sourceKeyMappings)
        }
        return result.applied
    }
    // Turning off is saved before anything is undone, so a later failure retries the undo instead of reapplying.
    func restore() throws {
        defaults.set(false, forKey: "active")
        try restoreSystem()
    }
    // Undoes this app's changes to macOS, leaving the saved activation choice alone. Quitting uses it too: logout or
    // restart can end the app with SIGTERM partway through, and the next launch applies again whatever was undone.
    func restoreSystem() throws {
        settingsUpdateDepth += 1
        defer { settingsUpdateDepth -= 1 }
        // The shortcut must not be restored while some keys still emit our target.
        try restoreMappings()
        try restoreSystemInputMenu()
        try restoreNextShortcut()
        try restoreShortcut()
    }
    // Applies again what restoreSystem undoes besides the mappings, which repair keeps: at launch,
    // and when a quit or an update stops partway while activation stays on.
    func resume() throws {
        guard !isUpdatingSettings, active, accessibilityTrusted() else { return }
        try shortcut(target: target)
        try updateSystemInputMenu()
        refreshSystemFKeys()
        try updateNextShortcut()
    }
    // The input menu's next-source shortcut (61), on an F-key of its own while added sources are on: a step of the cycle to
    // the menu's next source then needs no selections before it, as a step back to the previous one does not.
    var nextTarget: TargetKey? {
        guard active, addedSourcesEnabled else { return nil }
        let manual = Set(manualInternalKeys.values), foreign = keyboards.result.foreignTargets
        // macOS takes a system shortcut on these alone; F14, F15 and F20 did not switch.
        let free = [16, 13, 17, 18].map { targets[$0 - 13] }.filter {
            $0.name != target.name && !manual.contains($0.name) && !systemFKeys.contains($0.keyCode) && !foreign.contains($0.usage)
        }
        // The one set stays while it is free, so the shortcut is not written again.
        let managed = defaults.bool(forKey: "nextShortcutBackedUp") ? (defaults.object(forKey: "managedNextShortcutKeyCode") as? NSNumber)?.intValue : nil
        return free.first { $0.keyCode == managed } ?? free.first
    }
    // Set once the shortcut is written and active, so a pulse on that F-key switches.
    private(set) var liveNextTarget: TargetKey?
    var nextFailure = NextSourceFailure()
    func updateNextShortcut() throws {
        guard let next = nextTarget else { try restoreNextShortcut(); return }
        var keys = shortcutPreferences.read()
        let backedUp = defaults.bool(forKey: "nextShortcutBackedUp")
        if backedUp && Self.ownsShortcut(keys["61"], keyCode: next.keyCode) {
            // Written before but not activated.
            if defaults.bool(forKey: "nextActivatePending") {
                settingsUpdateDepth += 1
                defer { settingsUpdateDepth -= 1 }
                try shortcutPreferences.activate()
                defaults.removeObject(forKey: "nextActivatePending")
            }
            defaults.set(next.keyCode, forKey: "managedNextShortcutKeyCode")
            if liveNextTarget?.name != next.name { liveNextTarget = next }
            followedNext = nil
            return
        }
        settingsUpdateDepth += 1
        defer { settingsUpdateDepth -= 1 }
        let managed = (defaults.object(forKey: "managedNextShortcutKeyCode") as? NSNumber)?.intValue
        if !backedUp || !Self.ownsShortcut(keys["61"], keyCode: managed ?? -1) {
            defaults.set(keys["61"], forKey: "originalNextShortcut")
            defaults.set(true, forKey: "nextShortcutBackedUp")
        }
        liveNextTarget = nil; nextFailure.clear()
        defaults.removeObject(forKey: "nextRestorePending")
        keys["61"] = ["enabled": true, "value": ["type": "standard", "parameters": [65535, next.keyCode, 0]]] as [String: Any]
        defaults.set(true, forKey: "nextActivatePending")
        // Recorded once it is there: a failed write leaves the key before it, still this app's, which a backup would take as the
        // user's. A write that fails to sync can still leave the new key.
        do { try shortcutPreferences.write(keys) } catch {
            if Self.ownsShortcut(shortcutPreferences.read()["61"], keyCode: next.keyCode) { defaults.set(next.keyCode, forKey: "managedNextShortcutKeyCode") }
            throw error
        }
        defaults.set(next.keyCode, forKey: "managedNextShortcutKeyCode")
        try shortcutPreferences.activate()
        defaults.removeObject(forKey: "nextActivatePending")
        liveNextTarget = next
        followedNext = nil
    }
    // Gives the user's own next-source shortcut back, unless it was changed since.
    func restoreNextShortcut() throws {
        liveNextTarget = nil; nextFailure.clear()
        guard defaults.bool(forKey: "nextShortcutBackedUp") else { return }
        settingsUpdateDepth += 1
        defer { settingsUpdateDepth -= 1 }
        var keys = shortcutPreferences.read()
        let managed = (defaults.object(forKey: "managedNextShortcutKeyCode") as? NSNumber)?.intValue ?? -1
        let original = defaults.object(forKey: "originalNextShortcut")
        // Written but not activated last time.
        let resumeActivation = defaults.bool(forKey: "nextRestorePending") && Self.sameShortcut(keys["61"], original)
        if Self.ownsShortcut(keys["61"], keyCode: managed) {
            keys["61"] = original
            defaults.set(true, forKey: "nextRestorePending")
            try shortcutPreferences.write(keys)
            try shortcutPreferences.activate()
        } else if resumeActivation { try shortcutPreferences.activate() }
        for key in ["nextShortcutBackedUp", "originalNextShortcut", "managedNextShortcutKeyCode", "nextRestorePending", "nextActivatePending"] {
            defaults.removeObject(forKey: key)
        }
        followedNext = nil
    }
    func restoreShortcut() throws {
        settingsUpdateDepth += 1
        defer { settingsUpdateDepth -= 1 }
        guard defaults.bool(forKey: "shortcutBackedUp") else { return }
        var keys = shortcutPreferences.read()
        let original = defaults.object(forKey: "originalShortcut")
        let resumeActivation = defaults.bool(forKey: "shortcutRestorePending") && Self.sameShortcut(keys["60"], original)
        if Self.ownsShortcut(keys["60"], keyCode: managedShortcutKeyCode) {
            keys["60"] = original
            defaults.set(true, forKey: "shortcutRestorePending")
            try shortcutPreferences.write(keys)
            try shortcutPreferences.activate()
        } else if resumeActivation {
            // A previous write succeeded but activation failed. Retry before retiring the backup.
            try shortcutPreferences.activate()
        }
        defaults.removeObject(forKey: "shortcutBackedUp")
        defaults.removeObject(forKey: "originalShortcut")
        defaults.removeObject(forKey: "managedShortcutKeyCode")
        defaults.removeObject(forKey: "shortcutRestorePending")
    }
    func repair() throws {
        // Process.waitUntilExit pumps the main run loop. A timer/wake callback must not
        // restore a shortcut halfway through activation or enter a second restoration.
        guard !isUpdatingSettings else { return }
        if active { _ = try reconcile(); if try followNextTarget() { _ = try reconcile() } }
        else { try restore() }
    }
    // The free F-key can change as mappings are read, the first time on launch; the shortcut follows it, and the sources'
    // automatic F-keys with it. Tried once per change, so a failing write or activation does not repeat every second; any
    // explicit update or a wake tries again.
    @discardableResult func followNextTarget() throws -> Bool {
        let wanted = nextTarget?.keyCode
        let managed = defaults.bool(forKey: "nextShortcutBackedUp") ? (defaults.object(forKey: "managedNextShortcutKeyCode") as? NSNumber)?.intValue : nil
        let pending = defaults.bool(forKey: "nextRestorePending") || defaults.bool(forKey: "nextActivatePending")
        guard wanted != managed || pending, followedNext != .some(wanted) else { return false }
        followedNext = wanted
        try updateNextShortcut()
        return true
    }
    var followedNext: Int??
    func restoreMappings() throws {
        let result = keyboards.reconcile(sources: defaultSources, target: target.usage, active: false)
        // Normal repair is non-modal. Explicit quit must preserve undo state if cleanup failed.
        if result.pending > 0 { throw KeyboardError.verification }
    }

}
