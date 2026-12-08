import Foundation
import IOKit
import CryptoKit
import Darwin

enum KeyboardMode: String, Codable, CaseIterable {
    case on, `default`, off
    func applies(defaultEnabled: Bool) -> Bool {
        self == .on || (self == .default && defaultEnabled)
    }
}

struct KeyboardIdentity {
    let key: String
    let detail: String
    // Registry IDs identify a connection, never a saved user preference.
    init(properties: [String: String]) {
        let name = properties["Product"] ?? "키보드"
        let transport = properties["Transport"] ?? ""
        var parts = [properties["VendorID"] ?? "0", properties["ProductID"] ?? "0", transport]
        let serial = properties["SerialNumber"] ?? ""
        let unique = properties["PhysicalDeviceUniqueID"] ?? ""
        let location = properties["LocationID"] ?? "0"
        if !serial.isEmpty && serial != "0" {
            parts += ["serial", serial]
            detail = transport.isEmpty ? "키보드" : transport
        } else if !unique.isEmpty && unique != "0" {
            parts += ["physical", unique]
            detail = transport.isEmpty ? "키보드" : transport
        } else if properties["Built-In"] == "1" {
            parts += ["built-in", name]
            detail = "내장 키보드"
        } else if location != "0" && !location.isEmpty {
            parts += ["location", location, name]
            detail = "\(transport.isEmpty ? "키보드" : transport) · 포트 \(location)"
        } else {
            // Some virtual/anonymous devices expose no persistent identifier.
            // Be explicit that indistinguishable services share one preference.
            let normalizedName = name.hasPrefix("Karabiner DriverKit VirtualHIDKeyboard")
                ? "Karabiner DriverKit VirtualHIDKeyboard" : name
            parts += ["model", normalizedName]
            detail = "같은 모델에 함께 적용"
        }
        let data = try! JSONEncoder().encode(parts)
        key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct SavedKeyboard: Codable, Equatable {
    let key: String
    var name: String
    var detail: String
    var mode: KeyboardMode
    var sources: [UInt64]? = nil
}

protocol KeyboardDevice: AnyObject {
    var registryID: String { get }
    var name: String { get }
    var identity: KeyboardIdentity { get }
    // The number key events carry for the keyboard they came from.
    var serviceID: UInt64? { get }
    func readMappings() throws -> [Mapping]
    func writeMappings(_ mappings: [Mapping]) throws
}
extension KeyboardDevice {
    var serviceID: UInt64? { UInt64(registryID) }
}

enum KeyboardError: Error, LocalizedError {
    case enumeration, read, write, verification, conflict
    var errorDescription: String? {
        switch self {
        case .enumeration: return "키보드 목록을 확인하지 못했습니다."
        case .read: return "키보드 매핑을 읽지 못했습니다."
        case .write: return "키보드 매핑을 적용하지 못했습니다."
        case .verification: return "키보드 매핑 적용을 확인하지 못했습니다."
        case .conflict: return "전환 키가 다른 매핑에서 사용 중입니다."
        }
    }
}

final class HIDKeyboardDevice: KeyboardDevice {
    // A service must not outlive the client that created it.
    private let client: IOHIDEventSystemClient
    private let service: IOHIDServiceClient
    let registryID: String
    let serviceID: UInt64?
    let name: String
    let identity: KeyboardIdentity
    init(client: IOHIDEventSystemClient, service: IOHIDServiceClient) {
        self.client = client; self.service = service
        registryID = String(describing: IOHIDServiceClientGetRegistryID(service))
        serviceID = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value
        var properties: [String: String] = [:]
        for key in ["Product", "VendorID", "ProductID", "Transport", "SerialNumber", "PhysicalDeviceUniqueID", "LocationID", "Built-In"] {
            if let value = IOHIDServiceClientCopyProperty(service, key as CFString) {
                properties[key] = (value as? String) ?? (value as? NSNumber)?.stringValue
            }
        }
        name = properties["Product"] ?? "이름 없는 키보드"
        identity = KeyboardIdentity(properties: properties)
    }
    func readMappings() throws -> [Mapping] {
        guard let value = IOHIDServiceClientCopyProperty(service, "UserKeyMapping" as CFString) else { return [] }
        guard let mappings = value as? [Mapping] else { throw KeyboardError.read }
        return mappings
    }
    func writeMappings(_ mappings: [Mapping]) throws {
        guard IOHIDServiceClientSetProperty(service, "UserKeyMapping" as CFString, mappings as CFArray) else { throw KeyboardError.write }
    }
    // Creating a client takes about a millisecond, and discovery runs every second. A client lists its services only
    // when it is created, so it is kept only while its keyboards are the ones the kernel has now, which is cheap to read.
    // Names and identifiers are read again each time; they can arrive or change after the keyboard does.
    private static var cache: (keyboards: Set<UInt64>, client: IOHIDEventSystemClient, services: [IOHIDServiceClient])?
    // A client that lost the HID system can still list the same keyboards; after a failure, list them on a new one.
    static func invalidate() { cache = nil }
    static func discover() throws -> [KeyboardDevice] {
        let kernel = kernelKeyboards()
        if cache == nil || cache?.keyboards != kernel {
            let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
            guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { cache = nil; throw KeyboardError.enumeration }
            let keyboards = services.filter { IOHIDServiceClientConformsTo($0, 1, 6) != 0 }
                .map { ($0, (IOHIDServiceClientGetRegistryID($0) as? NSNumber)?.uint64Value) }.filter { local($0.1, kernel: kernel) }
            // A keyboard the HID system has not added or removed yet leaves the sets different, so the next call looks again.
            cache = (Set(keyboards.compactMap(\.1)), client, keyboards.map(\.0))
        }
        let current = cache!
        return current.services.map { HIDKeyboardDevice(client: current.client, service: $0) }
    }
    // Universal Control brings another Mac's keyboards as services hidd keeps, outside the kernel. Their keys are that
    // Mac's to map, macOS 27 refuses mappings on them, and listed they would never match the kernel's set.
    static func local(_ id: UInt64?, kernel: Set<UInt64>?) -> Bool {
        guard let kernel else { return true }
        return id.map(kernel.contains) ?? false
    }
    // Nil when the kernel cannot be asked; then the cached client is not trusted either.
    private static func kernelKeyboards() -> Set<UInt64>? {
        let matching = IOServiceMatching("IOHIDEventService") as NSMutableDictionary
        matching["DeviceUsagePairs"] = [["DeviceUsagePage": 1, "DeviceUsage": 6]]
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching as CFDictionary, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var keyboards: Set<UInt64> = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS { keyboards.insert(id) }
            IOObjectRelease(service)
        }
        return keyboards
    }
}

struct KeyboardFailure {
    var count: Int
    var name: String
    var reason: String
}

struct KeyboardReconcileResult {
    var applied = 0
    var selected = 0
    var pending = 0
    // Keyboards where another mapping already emits an extra key's target, so only the other keys apply, and those targets.
    var extraBlocked = 0
    var blockedTargets: Set<UInt64> = []
    // F-keys that other mappings on selected keyboards send, which an automatic one steps around.
    var foreignTargets: Set<UInt64> = []
}

// More keys with targets of their own, beside the Korean/English keys.
struct ExtraKey: Equatable {
    let source: UInt64
    let target: UInt64
}
// The extra keys' targets of a record, saved comma-separated; an older version saved one.
func extraTargets(_ value: String?) -> [UInt64] { (value ?? "").split(separator: ",").compactMap { UInt64($0) } }
func encodeExtraTargets(_ extras: [ExtraKey]) -> String? { extras.isEmpty ? nil : extras.map { String($0.target) }.joined(separator: ",") }

final class KeyboardManager {
    let defaults: UserDefaults
    let discover: () throws -> [KeyboardDevice]
    let invalidate: () -> Void
    private(set) var known: [String: SavedKeyboard]
    private(set) var connected: Set<String> = []
    // Connected keyboards by the number their key events carry.
    private var senders: [UInt64: String] = [:]
    private(set) var failures: [String: KeyboardFailure] = [:]
    private(set) var result = KeyboardReconcileResult()
    var defaultEnabled: Bool {
        get { defaults.object(forKey: "keyboardDefaultEnabled") == nil || defaults.bool(forKey: "keyboardDefaultEnabled") }
        set { defaults.set(newValue, forKey: "keyboardDefaultEnabled") }
    }
    var records: [String: [String: String]] {
        get { defaults.dictionary(forKey: "records") as? [String: [String: String]] ?? [:] }
        set { if newValue != records { defaults.set(newValue, forKey: "records") } }
    }
    var keyboards: [SavedKeyboard] {
        known.values.sorted {
            if connected.contains($0.key) != connected.contains($1.key) { return connected.contains($0.key) }
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.key < $1.key
        }
    }
    var warning: String? {
        let persistent = failures.values.filter { $0.count >= 3 }
        guard !persistent.isEmpty else { return nil }
        if let listFailure = failures["enumeration"], listFailure.count >= 3 {
            return "키보드 목록을 확인하지 못해 다시 시도하고 있습니다."
        }
        return "일부 키보드에 설정을 적용하지 못해 다시 시도하고 있습니다."
    }
    var warningDetails: String? {
        let details = failures.values.filter { $0.count >= 3 }
            .sorted { $0.name < $1.name }.map { "\($0.name): \($0.reason)" }
        return details.isEmpty ? nil : details.joined(separator: "\n")
    }
    static var bootSession: String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &value, &size, nil, 0) == 0 else { return nil }
        return String(cString: value)
    }
    init(defaults: UserDefaults, discover: @escaping () throws -> [KeyboardDevice] = HIDKeyboardDevice.discover,
         invalidate: @escaping () -> Void = HIDKeyboardDevice.invalidate, bootSession: String? = KeyboardManager.bootSession) {
        self.defaults = defaults; self.discover = discover; self.invalidate = invalidate
        known = defaults.data(forKey: "knownKeyboards").flatMap { try? JSONDecoder().decode([String: SavedKeyboard].self, from: $0) } ?? [:]
        if let bootSession {
            if let previousBoot = defaults.string(forKey: "keyboardRecordsBoot"), previousBoot != bootSession {
                // HID mappings do not survive reboot. An old registry ID can belong to a different device now.
                defaults.removeObject(forKey: "records")
            }
            defaults.set(bootSession, forKey: "keyboardRecordsBoot")
        }
        // Before keyboards could hold combinations, Default's applied to every keyboard. A keyboard with keys of its own
        // from then keeps them, once.
        if !defaults.bool(forKey: "keyboardCombos") {
            let combos = decodeSources(defaults.string(forKey: "source")).filter(spaceCombos.contains)
            if !combos.isEmpty, known.values.contains(where: { $0.sources != nil }) {
                for (key, keyboard) in known { if let own = keyboard.sources { known[key]?.sources = selectable(own + combos, from: hangulKeys) } }
                saveKnown()
            }
            defaults.set(true, forKey: "keyboardCombos")
        }
    }
    private func saveKnown() { defaults.set(try! JSONEncoder().encode(known), forKey: "knownKeyboards") }
    func setMode(_ mode: KeyboardMode, for key: String) {
        guard known[key] != nil else { return }
        known[key]?.mode = mode; saveKnown()
    }
    func setSources(_ sources: [UInt64]?, for key: String) {
        guard known[key] != nil else { return }
        known[key]?.sources = sources.flatMap { selectable($0, from: hangulKeys) }; saveKnown()
    }
    // Only single keys are mapped per keyboard; Space combinations never reach HID.
    func sources(for device: KeyboardDevice, default fallback: [UInt64]) -> [UInt64] { sources(device.identity.key, default: fallback) }
    func isSelected(_ device: KeyboardDevice) -> Bool { isSelected(device.identity.key) }
    // A keyboard's own keys, or Default's. A keyboard not seen yet (nil) starts on Default.
    private func chosen(_ key: String?, default fallback: [UInt64]) -> [UInt64] {
        key.flatMap { known[$0]?.sources }.flatMap { selectable($0, from: hangulKeys) } ?? fallback
    }
    private func sources(_ key: String?, default fallback: [UInt64]) -> [UInt64] { selectable(chosen(key, default: fallback)) ?? [] }
    private func isSelected(_ key: String?) -> Bool { (key.flatMap { known[$0] }?.mode ?? .default).applies(defaultEnabled: defaultEnabled) }
    // Whether some keyboard uses `source`, counting keyboards not connected yet.
    func maps(_ source: UInt64, default fallback: [UInt64]) -> Bool {
        ([nil] + known.keys.map(Optional.some)).contains { isSelected($0) && chosen($0, default: fallback).contains(source) }
    }
    // The Space combinations for a key event from `sender`: the keyboard's own or Default's, none on a keyboard left out.
    // Keys that name no connected keyboard, as posted ones and another Mac's, follow Default.
    func combos(sender: UInt64?, default fallback: [UInt64]) -> [UInt64] {
        guard let key = sender.flatMap({ senders[$0] }) else { return fallback.filter(spaceCombos.contains) }
        return isSelected(key) ? chosen(key, default: fallback).filter(spaceCombos.contains) : []
    }
    // Whether `sender` is a connected keyboard that is left out.
    func leftOut(sender: UInt64?) -> Bool { sender.flatMap { senders[$0] }.map { !isSelected($0) } ?? false }
    func snapshot() throws -> [KeyboardDevice] {
        let devices = try discover()
        connected = Set(devices.map { $0.identity.key })
        senders = Dictionary(devices.compactMap { device in device.serviceID.map { ($0, device.identity.key) } }, uniquingKeysWith: { first, _ in first })
        var updated = known
        for device in devices {
            let key = device.identity.key
            updated[key] = SavedKeyboard(key: key, name: device.name, detail: device.identity.detail, mode: known[key]?.mode ?? .default, sources: known[key]?.sources)
        }
        if updated != known { known = updated; saveKnown() }
        return devices
    }
    private func failed(_ key: String, name: String, error: Error) {
        failures[key] = KeyboardFailure(count: min((failures[key]?.count ?? 0) + 1, 3), name: name, reason: error.localizedDescription)
    }
    private func setVerified(_ desired: [Mapping], current: [Mapping], device: KeyboardDevice) throws {
        guard !mappingEqual(current, desired) else { return }
        try device.writeMappings(desired)
        guard mappingEqual(try device.readMappings(), desired) else { throw KeyboardError.verification }
    }
    // Compare semantic entries, not an incidental array order from a driver.
    static func canonical(_ mappings: [Mapping]) -> [String] {
        mappings.map { row in row.keys.sorted().map { "\($0)=\(row[$0]!)" }.joined(separator: ",") }.sorted()
    }
    private func mappingEqual(_ lhs: [Mapping], _ rhs: [Mapping]) -> Bool { Self.canonical(lhs) == Self.canonical(rhs) }
    private typealias Undo = (source: UInt64, original: UInt64?)
    // Pairs keys and originals by position, so one unreadable entry cannot shift the rest.
    private static func undo(_ record: [String: String]) -> [Undo] {
        let originals = (record["original"] ?? "").split(separator: ",", omittingEmptySubsequences: false)
        return (record["source"] ?? "").split(separator: ",", omittingEmptySubsequences: false).enumerated().compactMap { index, part in
            UInt64(part).map { (source: $0, original: index < originals.count ? UInt64(originals[index]) : nil) }
        }
    }
    private static func record(_ undo: [Undo], target: String) -> [String: String] {
        ["source": encodeSources(undo.map(\.source)), "original": undo.map { $0.original.map(String.init) ?? "none" }.joined(separator: ","), "target": target]
    }
    // Gives each recorded key except `keeping` its original mapping back, if it still emits our target.
    private static func restored(_ current: [Mapping], record: [String: String], keeping: [UInt64] = []) -> [Mapping] {
        let owned = [record["target"], record["pendingTarget"]].compactMap { $0.flatMap { UInt64($0) } }
            + extraTargets(record["extraTarget"]) + extraTargets(record["pendingExtraTarget"])
        var desired = current
        for (source, original) in undo(record) where !keeping.contains(source)
        && current.contains(where: { $0[srcKey]?.uint64Value == source && $0[dstKey].map { owned.contains($0.uint64Value) } == true }) {
            desired.removeAll { $0[srcKey]?.uint64Value == source }
            if let original { desired.append([srcKey: NSNumber(value: source), dstKey: NSNumber(value: original)]) }
        }
        return desired
    }
    // Away, the undo stays: another user's session may still map the same keys when this one comes back, and those are
    // no originals. The keys are given back once, as that session maps them again meanwhile.
    private func restore(_ device: KeyboardDevice, away: Bool = false) throws {
        var saved = records
        guard let old = saved[device.registryID], UInt64(old["target"] ?? "") != nil else { return }
        if old["away"] == nil {
            let current = try device.readMappings()
            try setVerified(Self.restored(current, record: old), current: current, device: device)
        }
        if away { saved[device.registryID]?["away"] = "1" } else { saved.removeValue(forKey: device.registryID) }
        records = saved
    }
    private func apply(_ device: KeyboardDevice, sources: [UInt64], target: UInt64, extras: [ExtraKey] = []) throws {
        let current = try device.readMappings()
        var saved = records
        let old = saved[device.registryID]
        let all = sources + extras.map(\.source)
        // Check before any write, so a conflict leaves the working keys mapped.
        guard !targetConflict(current, sources: all, target: target, owned: old) else { throw KeyboardError.conflict }
        // One write changes the key set: dropped keys get their originals back, kept keys keep their undo.
        let pairs = sources.map { ExtraKey(source: $0, target: target) } + extras
        let desired = pairs.reduce(old.map { Self.restored(current, record: $0, keeping: all) } ?? current) {
            merged($0, source: $1.source, previous: $1.source, original: nil, target: $1.target)
        }
        let extraTarget = encodeExtraTargets(extras)
        if let old, old["away"] == nil, old["source"] == encodeSources(all), old["target"] == String(target), old["extraTarget"] == extraTarget,
           old["pendingTarget"] == nil, old["pendingExtraTarget"] == nil, mappingEqual(current, desired) { return }
        let previous = old.map(Self.undo) ?? []
        // A key already sending the F-key it gets, as one left behind by a run that ended without its undo, has no original:
        // giving it back would leave the key sending that F-key.
        func original(_ source: UInt64) -> UInt64? {
            guard let mapped = current.first(where: { $0[srcKey]?.uint64Value == source })?[dstKey]?.uint64Value else { return nil }
            return pairs.contains { $0.source == source && $0.target == mapped } ? nil : mapped
        }
        let kept: [Undo] = all.map { source in previous.first { $0.source == source } ?? (source, original(source)) }
        // Dropped keys stay in the undo until the write is verified, so a failed write can still restore them.
        var pending = Self.record(kept + previous.filter { !all.contains($0.source) }, target: old?["target"] ?? String(target))
        // Save undo before touching hardware; remember both outcomes of a failed readback.
        pending["pendingTarget"] = String(target)
        pending["extraTarget"] = old?["extraTarget"]; pending["pendingExtraTarget"] = extraTarget
        saved[device.registryID] = pending; records = saved
        try setVerified(desired, current: current, device: device)
        var record = Self.record(kept, target: String(target))
        record["extraTarget"] = extraTarget
        saved[device.registryID] = record; records = saved
    }
    // `extras` go on every selected keyboard where they are not Korean/English keys already.
    // `away` gives selected keyboards their own keys back for the lock screen or another user's session, still counting them.
    @discardableResult func reconcile(sources fallback: [UInt64], target: UInt64, active: Bool, away: Bool = false, extras: [ExtraKey] = []) -> KeyboardReconcileResult {
        var next = KeyboardReconcileResult()
        let devices: [KeyboardDevice]
        do { devices = try snapshot(); failures.removeValue(forKey: "enumeration") }
        catch { failed("enumeration", name: "키보드 목록", error: error); next.pending = 1; next.foreignTargets = result.foreignTargets; next.blockedTargets = result.blockedTargets; result = next; return next }
        let present = Set(devices.map(\.registryID))
        failures = failures.filter { present.contains($0.key) }
        var failedIDs: Set<String> = []
        var stale = false, unread = away
        for device in devices {
            let selected = active && isSelected(device)
            if selected { next.selected += 1 }
            // With only Space combinations chosen, a keyboard has nothing to map.
            let keys = selected && !away ? sources(for: device, default: fallback) : []
            var own = selected && !away ? extras.filter { !keys.contains($0.source) } : []
            if selected, !away {
                if let mappings = try? device.readMappings() {
                    let fKeys = Set(targets.map(\.usage)), ours = Set(keys + extras.map(\.source)), record = records[device.registryID]
                    next.foreignTargets.formUnion(mappings.compactMap { mapping in
                        guard let target = mapping[dstKey]?.uint64Value, fKeys.contains(target), !ours.contains(mapping[srcKey]?.uint64Value ?? 0),
                              !owns(record, mapping) else { return nil }
                        return target
                    })
                } else { unread = true }
            }
            do {
                // An extra key never costs the Korean/English keys: if its target is taken, it waits.
                if !own.isEmpty, let mappings = try? device.readMappings() {
                    let taken = own.filter {
                        targetConflict(mappings, sources: keys + own.map(\.source), target: $0.target, owned: records[device.registryID])
                    }
                    if !taken.isEmpty { own.removeAll(where: taken.contains); next.extraBlocked += 1; next.blockedTargets.formUnion(taken.map(\.target)) }
                }
                if !keys.isEmpty || !own.isEmpty { try apply(device, sources: keys, target: target, extras: own); next.applied += 1 }
                else { try restore(device, away: selected && away) }
                failures.removeValue(forKey: device.registryID)
            } catch {
                failedIDs.insert(device.registryID)
                failed(device.registryID, name: device.name, error: error)
                // A conflict is the mappings' state; anything else may be the HID client.
                if error as? KeyboardError != .conflict { stale = true }
            }
        }
        if stale { invalidate() }
        if !failedIDs.isEmpty {
            // A removal between enumeration and write is expected; do not warn about it.
            if let latest = try? snapshot() {
                let live = Set(latest.map(\.registryID))
                failures = failures.filter { live.contains($0.key) }
                failedIDs.formIntersection(live)
            }
        }
        next.pending = failedIDs.count
        // Away or on a failed read, other mappings are not seen; the F-keys they last sent still count, so nothing moves onto them meanwhile.
        if unread && next.selected > 0 { next.foreignTargets.formUnion(result.foreignTargets) }
        result = next
        return next
    }
}
