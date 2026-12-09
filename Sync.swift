import AppKit
import Carbon
import CryptoKit
import SystemConfiguration

// Input source sync between the gksdud of several machines. What goes over is the source a switch ends in, never the key:
// a keyboard reaches the other machine through Universal Control or a remote desktop app in its own way, with its own
// delay, and a state can be applied twice or late without switching twice.
enum SyncMode: String, CaseIterable {
    case off, remote, always
    var title: String { self == .off ? "끔" : self == .remote ? "원격 조작 중" : "항상" }
}

// The newest switch wins on every machine: by its clock, then by the machine that made it.
struct SyncState: Codable, Equatable {
    var clock: UInt64
    var origin: String
    var source: String
    var language: String
    func newer(than other: SyncState) -> Bool { clock != other.clock ? clock > other.clock : origin > other.origin }
}

struct SyncMessage: Codable, Equatable {
    var device: String
    var name: String
    var clock: UInt64
    // A switch just made (`fresh`), or the newest one the sender knows, sent now and then for a machine that missed it.
    var state: SyncState?
    var fresh: Bool
    // Made while one machine was typing on another, or said again by the one that is typing there now.
    var session: Bool
    // From a machine asking to be connected, sealed with the token this one handed it: where it is reached.
    var join: [String]? = nil
    // Half of the key of two machines: the asking machine's with what it asks, the other's once a person there accepts.
    // The key is made of the two, and is on neither machine before that.
    var half: String? = nil
    // From a machine that does not hear the one it writes to, as after its sync was turned off and on: answer now.
    var greet: Bool? = nil
    // Sealed with what is left of a key that was dropped: the sender removed this machine (true), or heard that this
    // machine removed it (false).
    var leave: Bool? = nil
}

// Another machine this one syncs with. `key` seals what goes between the two. It is made when a person accepts the
// connection, is known to no third machine, and is dropped on both when either removes the other.
struct SyncPeer: Codable, Equatable {
    var id: String
    var name: String
    var hosts: [String]
    var key: String
}

// A machine removed here that may not have heard so. Its key is gone: `key` is what is left of it, which tells that
// machine and reads nothing.
struct SyncLeft: Codable, Equatable {
    var id: String
    var hosts: [String]
    var key: String
}

// What a machine with its device list open tells the others that look for it: who it is, where it is reached and the
// token to ask it with, good while that list stays open.
struct SyncOffer: Codable, Equatable {
    static let prefix = "gksdud-sync:"
    var id: String
    var name: String
    var hosts: [String]
    var token: String
    var text: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return Self.prefix + SyncCipher.written(data)
    }
    init(id: String, name: String, hosts: [String], token: String) { self.id = id; self.name = name; self.hosts = hosts; self.token = token }
    init?(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.prefix) else { return nil }
        guard let data = SyncCipher.data(String(text.dropFirst(Self.prefix.count))), let offer = try? JSONDecoder().decode(SyncOffer.self, from: data),
              !offer.id.isEmpty, !offer.token.isEmpty, !offer.hosts.isEmpty, offer.hosts.count <= 16 else { return nil }
        self = offer
    }
}

// What goes over the port.
enum SyncPacket: Equatable {
    // Sealed with the key of two machines, with what is left of one that was dropped, or with the token of an offer
    // while one machine asks the other.
    case message(SyncMessage, key: String)
    // A machine with its device list open asks who else has, and is answered with an offer.
    case probe
    case offer(String)
}

// Only a machine with the key reads a message.
struct SyncCipher {
    private let key: SymmetricKey
    init(_ secret: String) { key = SymmetricKey(data: SHA256.hash(data: Data(("gksdud-sync-1:" + secret).utf8))) }
    func seal(_ message: SyncMessage) -> Data? {
        guard let plain = try? JSONEncoder().encode(message) else { return nil }
        return try? ChaChaPoly.seal(plain, using: key).combined
    }
    func open(_ data: Data) -> SyncMessage? {
        guard let box = try? ChaChaPoly.SealedBox(combined: data), let plain = try? ChaChaPoly.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(SyncMessage.self, from: plain)
    }
    static func written(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func data(_ text: String) -> Data? {
        var body = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        return Data(base64Encoded: body)
    }
    static func random(_ count: Int) -> String {
        var random = SystemRandomNumberGenerator()
        return written(Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &random) }))
    }
    // What an offer's token seals with, apart from the keys.
    static func invitation(_ token: String) -> String { "invitation:" + token }
    // A machine's half of a key, made for one asking or one accepting: what it keeps, and what it sends.
    static func half() -> (secret: Curve25519.KeyAgreement.PrivateKey, text: String) {
        let secret = Curve25519.KeyAgreement.PrivateKey()
        return (secret, written(secret.publicKey.rawRepresentation))
    }
    // The key of two machines, the same on both: from the half each kept and the half the other sent, for this token
    // and these two alone.
    static func pair(_ secret: Curve25519.KeyAgreement.PrivateKey, with half: String, token: String, asker: String, accepter: String) -> String? {
        guard let raw = data(half), let other = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw),
              let shared = try? secret.sharedSecretFromKeyAgreement(with: other) else { return nil }
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(token.utf8), sharedInfo: Data("gksdud-sync-pair:\(asker):\(accepter)".utf8), outputByteCount: 32)
        return key.withUnsafeBytes { written(Data($0)) }
    }
    // What is left of a key that was dropped. It reads nothing sealed with the key and does not lead back to it.
    static func parting(_ key: String) -> String { written(Data(SHA256.hash(data: Data(("gksdud-sync-leave:" + key).utf8)))) }
}

// What this machine knows of the group's switches. The clock follows the wall clock and every message heard, so a switch
// made after hearing another always counts as newer.
struct SyncLedger {
    // What the machine typing here said before this one noticed it is being typed on waits this long for that. That
    // machine says it again sooner.
    static let hold: TimeInterval = 30
    let device: String
    private(set) var clock: UInt64
    // The newest state taken here, made here or elsewhere.
    private(set) var newest: SyncState?
    private var held: (state: SyncState, at: TimeInterval)?
    init(device: String, nowMs: UInt64) { self.device = device; clock = nowMs }
    mutating func publish(source: String, language: String, nowMs: UInt64) -> SyncState {
        // A clock at the end, as a machine gone wrong could send, stays there.
        clock = max(clock, nowMs); if clock < .max { clock += 1 }
        let state = SyncState(clock: clock, origin: device, source: source, language: language)
        newest = state; held = nil
        return state
    }
    enum Verdict { case ignore, adopt, hold }
    // A switch is heard from the machine that made it, or as this machine's own said back to it: one machine does not
    // pass on another's. `mode` is off while this machine takes no switches, such as on the lock screen.
    mutating func receive(_ message: SyncMessage, mode: SyncMode, inSession: Bool, now: TimeInterval) -> Verdict {
        clock = max(clock, message.clock)
        guard message.device != device, let state = message.state else { return .ignore }
        clock = max(clock, state.clock)
        guard state.origin == message.device || state.origin == device, newest.map(state.newer(than:)) ?? true else { return .ignore }
        switch mode {
        case .off: return .ignore
        case .always:
            newest = state; held = nil
            return .adopt
        case .remote:
            // Only between the machines of a remote session.
            guard message.session else { return .ignore }
            // One that comes late does not take the place of a newer one waiting. The same one said again waits on.
            guard inSession else {
                if let held, held.state.newer(than: state) { return .ignore }
                held = (state, now); return .hold
            }
            newest = state; held = nil
            return .adopt
        }
    }
    // What a machine is told now and then, for one that missed a switch: the newest here if it or this machine made it.
    // A third machine's switch is its own to tell, and an older one made here would take the machine told somewhere
    // none of the others is.
    func told(_ peer: String) -> SyncState? {
        guard let newest, newest.origin == peer || newest.origin == device else { return nil }
        return newest
    }
    // The first remote input comes after the source the controlling machine sent on its way in, any time later.
    mutating func sessionBegan(now: TimeInterval) -> SyncState? {
        defer { held = nil }
        guard let held, now - held.at < Self.hold, newest.map(held.state.newer(than:)) ?? true else { return nil }
        newest = held.state
        return held.state
    }
}

// The settings, kept with the others.
// What the settings were last read as. Every packet, from anyone, has each key tried on it, so the lists are read again
// only when they change.
final class SyncCache {
    var peers: (data: Data, list: [SyncPeer])?
    var left: (data: Data, list: [SyncLeft])?
}
struct SyncStore {
    let defaults: UserDefaults
    var cache: SyncCache?
    var peers: [SyncPeer] {
        get {
            guard let data = defaults.data(forKey: "sync.devices") else { return [] }
            if let kept = cache?.peers, kept.data == data { return kept.list }
            let list = (try? JSONDecoder().decode([SyncPeer].self, from: data)) ?? []
            cache?.peers = (data, list)
            return list
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "sync.devices") }
    }
    var left: [SyncLeft] {
        get {
            guard let data = defaults.data(forKey: "sync.left") else { return [] }
            if let kept = cache?.left, kept.data == data { return kept.list }
            let list = (try? JSONDecoder().decode([SyncLeft].self, from: data)) ?? []
            cache?.left = (data, list)
            return list
        }
        nonmutating set { if newValue.isEmpty { defaults.removeObject(forKey: "sync.left") } else { defaults.set(try? JSONEncoder().encode(newValue), forKey: "sync.left") } }
    }
    var device: String {
        if let id = defaults.string(forKey: "sync.device") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "sync.device")
        return id
    }
    // More machines to look for than Tailscale lists, for trying this out where there is no tailnet.
    var probes: [String] { defaults.stringArray(forKey: "sync.probe") ?? [] }
}

// The Tailscale on this Mac.
enum Tailnet {
    static let tools = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale"]
    // The addresses of the other Macs of the tailnet that are on. Tailscale knows them without asking the network.
    static func macs() -> [String] {
        guard let tool = tools.first(where: FileManager.default.isExecutableFile(atPath:)) else { return [] }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = ["status", "--json"]
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice; process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return macs(in: data)
    }
    static func macs(in status: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: status) as? [String: Any], let peers = root["Peer"] as? [String: Any] else { return [] }
        let found = peers.values.compactMap { $0 as? [String: Any] }.filter { $0["OS"] as? String == "macOS" && $0["Online"] as? Bool == true }
        return Array(found.compactMap { ($0["TailscaleIPs"] as? [String])?.first }.sorted().prefix(32))
    }
    // An address Tailscale gives out. What is sent there goes to that machine alone, sealed by Tailscale.
    static func holds(_ address: Data) -> Bool {
        let bytes = [UInt8](SyncLink.machine(address))
        guard bytes.count == 16 else { return false }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff { return bytes[12] == 100 && bytes[13] & 0xc0 == 64 }
        return Array(bytes[0..<6]) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]
    }
}

// One UDP socket for both directions and both address families. Addresses are sockaddr_in6 bytes.
final class SyncLink {
    static let port: UInt16 = 26475
    private var descriptor: Int32 = -1
    private var source: DispatchSourceRead?
    var receive: ((Data, Data) -> Void)?
    var isOpen: Bool { descriptor >= 0 }
    deinit { close() }
    func open() -> Bool {
        guard !isOpen else { return true }
        let socket = Darwin.socket(AF_INET6, SOCK_DGRAM, 0)
        guard socket >= 0 else { return false }
        var off: Int32 = 0
        setsockopt(socket, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
        // The programs this app runs must not hold the port.
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC); _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = Self.port.bigEndian; address.sin6_addr = in6addr_any
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        guard bound == 0 else { Darwin.close(socket); return false }
        descriptor = socket
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .main)
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
        self.source = source
        return true
    }
    func close() {
        source?.cancel(); source = nil; descriptor = -1
    }
    private func read() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        // A few at a time: whatever is left calls this again, after the keys and the rest of what the app has to do.
        for _ in 0..<32 where descriptor >= 0 {
            var from = sockaddr_in6(), length = socklen_t(MemoryLayout<sockaddr_in6>.size)
            let count = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length) }
            }
            guard count > 0 else { return }
            from.sin6_flowinfo = 0
            receive?(Data(buffer[0..<count]), Data(bytes: &from, count: MemoryLayout<sockaddr_in6>.size))
        }
    }
    func send(_ data: Data, to address: Data) {
        guard isOpen, address.count == MemoryLayout<sockaddr_in6>.size else { return }
        data.withUnsafeBytes { bytes in
            address.withUnsafeBytes { target in
                _ = sendto(descriptor, bytes.baseAddress, bytes.count, 0, target.bindMemory(to: sockaddr.self).baseAddress, socklen_t(address.count))
            }
        }
    }
    // A port of its own after the name, for a machine reached through a forwarded port: name:port or [IPv6 address]:port.
    static func split(_ host: String) -> (name: String, port: UInt16) {
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") {
            let rest = host[host.index(after: end)...]
            return (String(host[host.index(after: host.startIndex)..<end]), rest.hasPrefix(":") ? UInt16(rest.dropFirst()) ?? port : port)
        }
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, let number = UInt16(parts[1]) { return (String(parts[0]), number) }
        return (host, port)
    }
    // Every address of a host name or a written address, IPv4 ones as IPv6 holds them. This waits for the name server.
    static func resolve(_ host: String) -> [Data] {
        var hints = addrinfo()
        hints.ai_family = AF_INET6; hints.ai_socktype = SOCK_DGRAM; hints.ai_flags = AI_V4MAPPED | AI_ALL
        var list: UnsafeMutablePointer<addrinfo>?
        let (name, port) = split(host)
        guard getaddrinfo(name, String(port), &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var result: [Data] = [], next = list
        while let info = next {
            if info.pointee.ai_family == AF_INET6, let found = info.pointee.ai_addr, Int(info.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var address = found.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                address.sin6_flowinfo = 0
                let data = Data(bytes: &address, count: MemoryLayout<sockaddr_in6>.size)
                if !result.contains(data) { result.append(data) }
            }
            next = info.pointee.ai_next
        }
        return Array(result.prefix(4))
    }
    // The machine an address belongs to, whichever port and interface it came by.
    static func machine(_ address: Data) -> Data {
        guard address.count == MemoryLayout<sockaddr_in6>.size else { return address }
        return address.withUnsafeBytes { withUnsafeBytes(of: $0.load(as: sockaddr_in6.self).sin6_addr) { Data($0) } }
    }
    static func text(_ address: Data) -> String {
        guard address.count == MemoryLayout<sockaddr_in6>.size else { return "" }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let found = address.withUnsafeBytes { getnameinfo($0.bindMemory(to: sockaddr.self).baseAddress, socklen_t(address.count), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) }
        guard found == 0 else { return "" }
        let text = String(cString: name)
        return text.hasPrefix("::ffff:") ? String(text.dropFirst(7)) : text
    }
    // An address as it is written to be reached again: with its port when that is not the usual one.
    static func written(_ address: Data) -> String {
        let name = text(address)
        guard !name.isEmpty, address.count == MemoryLayout<sockaddr_in6>.size else { return "" }
        let number = address.withUnsafeBytes { UInt16(bigEndian: $0.load(as: sockaddr_in6.self).sin6_port) }
        return number == port ? name : name.contains(":") ? "[\(name)]:\(number)" : "\(name):\(number)"
    }
    // What another machine can write to reach this one: its Tailscale address, or without Tailscale its name and the
    // addresses it has.
    static func localNames() -> [String] {
        var names: [String] = [], tailnet: [String] = []
        var host = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        if gethostname(&host, host.count - 1) == 0, case let name = String(cString: host), !name.isEmpty { names.append(name) }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return names }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next {
            next = entry.pointee.ifa_next
            let interface = String(cString: entry.pointee.ifa_name)
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0, entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  // Not the bridges this Mac makes for its virtual machines.
                  !interface.hasPrefix("bridge") else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let name = String(cString: text)
            if interface.hasPrefix("utun"), resolve(name).first.map(Tailnet.holds) == true { tailnet.append(name) }
            else if !name.hasPrefix("169.254.") && !names.contains(name) { names.append(name) }
        }
        return tailnet.isEmpty ? names : tailnet
    }
}

final class Sync {
    // Off in tests, which must not open the port the installed app uses.
    static var system = true
    static let probe = Data("gksdud-sync?".utf8)
    // How long a machine asks another to be connected, which a person there has to accept, how long one that asked is
    // listed after it was last heard asking, and how long a machine found stays listed after its last answer.
    static let joinLife: TimeInterval = 60, askLife: TimeInterval = 5, foundLife: TimeInterval = 10, eagerLife: TimeInterval = 10
    // How long a switch from another machine may take to land here.
    static let landing: TimeInterval = 3
    struct Device: Equatable { var name: String; var address: Data; var heard: TimeInterval }
    // A machine asked from here to be connected, until a person there accepts. `half` is this machine's part of the key.
    struct Joining { var name: String; var hosts: [String]; var token: String; var secret: Curve25519.KeyAgreement.PrivateKey; var half: String; var deadline: TimeInterval }
    // A machine that asks to be connected here, until it is accepted or stops asking.
    struct Asking: Equatable { var message: SyncMessage; var hosts: [String]; var address: Data; var token: String; var at: TimeInterval }
    // A machine accepted here, until it is heard with the key the two now have: `asked` is the half it brought, `answer`
    // the one it is sent, `at` when it last asked.
    struct Settling: Equatable {
        var name: String; var hosts: [String]; var address: Data; var key: String; var token: String; var asked: String; var answer: String
        var at: TimeInterval; var deadline: TimeInterval
    }
    struct Found: Equatable { var offer: SyncOffer; var address: Data; var at: TimeInterval }
    unowned let owner: AppDelegate
    let link = SyncLink()
    // This machine's ID is made the first time sync is used.
    private(set) lazy var ledger = SyncLedger(device: store.device, nowMs: wallMs())
    private var ciphers: [String: SyncCipher] = [:]
    // The port could not be opened, which another program holding it does.
    private(set) var failed = false
    // The machines heard from lately, by their IDs.
    private(set) var devices: [String: Device] = [:]
    private(set) var joining: [String: Joining] = [:]
    private(set) var asking: [String: Asking] = [:]
    private(set) var settling: [String: Settling] = [:]
    // A machine that was not connected in time, to be told once.
    private var unanswered: String?
    private var connectedAt: [String: TimeInterval] = [:]
    // What is left of each key, and the machines just removed that are told so until they answer: by what is left of
    // their keys.
    private var partings: [String: String] = [:]
    private var telling: [String: (addresses: [Data], until: TimeInterval)] = [:]
    private var toldAt: [String: TimeInterval] = [:]
    // While the device list is open, this machine looks for others on the tailnet whose list is open too, answers them
    // and lists the ones that ask to be connected. At no other time does anything go to a machine that is not connected.
    var pairing = false {
        didSet {
            guard pairing != oldValue else { return }
            found.removeAll(); asking.removeAll(); unanswered = nil
            token = pairing ? SyncCipher.random(16) : nil
            listedAt = -.infinity; probedAt = -.infinity
            pairingEnds = nil; if pairing { pairingSince = now() }
        }
    }
    // The device list keeps it so while it is open. A command does for a while, which each further one starts again,
    // and which goes on when the list is closed before it is over.
    var listOpen = false {
        didSet {
            guard listOpen != oldValue else { return }
            if listOpen { pairing = true } else if pairingEnds.map({ now() > $0 }) ?? true { pairing = false }
        }
    }
    var pairingEnds: TimeInterval?
    private(set) var pairingSince = -TimeInterval.infinity
    static let commandLife: TimeInterval = 120, searchLife: TimeInterval = 8
    func look(for life: TimeInterval = Sync.commandLife) {
        pairing = true; pairingEnds = now() + life
        update()
    }
    // The other machines may not have answered yet.
    var searching: Bool { pairing && now() - pairingSince < Self.searchLife }
    // Handed to the machines that find this one, to ask with. A new one each time the list opens.
    private var token: String?
    private(set) var found: [String: Found] = [:]
    var tailnet: () -> [String] = Tailnet.macs
    private(set) var candidates: [Data] = []
    private var listing = false, listedAt = -TimeInterval.infinity, probedAt = -TimeInterval.infinity
    private var resolved: [String: (addresses: [Data], at: TimeInterval)] = [:]
    private var resolving: Set<String> = []
    // The source here that the group's newest switch means, nil when this machine has none for it.
    private(set) var shared: String?
    private var observed: String?
    // The sources that switches from other machines are on their way to, and when each set out.
    private var led: [String: TimeInterval] = [:]
    // On the lock screen and for a moment after, where the system selects sources of its own.
    private var away = false, backAt: TimeInterval?
    // The newest switch heard while this machine took none, as on the lock screen or paused.
    private var missed: SyncMessage?
    // When a switch last came from another machine.
    private(set) var heardAt = -TimeInterval.infinity
    private var helloMs: UInt64 = 0
    // When sync was last turned on or a machine was connected. For a while after, one not heard yet is written to more often.
    private var startedAt: TimeInterval?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var wallMs: () -> UInt64 = { UInt64(max(Date().timeIntervalSince1970, 0) * 1000) }
    var current: () -> InputSourceIdentity?
    var select: (InputSourceIdentity, InputSourceIdentity) -> Void
    // Tests take what would go out here.
    var deliver: ((SyncPacket, [Data]) -> Void)?
    private let cache = SyncCache()
    var store: SyncStore { SyncStore(defaults: owner.engine.defaults, cache: cache) }
    lazy var name = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    var localNames: () -> [String] = SyncLink.localNames

    init(owner: AppDelegate) {
        self.owner = owner
        current = { [unowned owner] in owner.logicalSource ?? owner.currentSource }
        select = { [unowned owner] target, current in owner.syncSelect(target, from: current) }
        link.receive = { [weak self] data, from in
            guard let self else { return }
            if let packet = self.read(data) { self.take(packet, from: from) } else { self.remind(from) }
        }
    }
    private func cipher(_ key: String) -> SyncCipher {
        if let cipher = ciphers[key] { return cipher }
        let cipher = SyncCipher(key)
        ciphers[key] = cipher
        return cipher
    }
    private func read(_ data: Data) -> SyncPacket? {
        if data == Self.probe { return .probe }
        if data.starts(with: Data(SyncOffer.prefix.utf8)) { return String(data: data, encoding: .utf8).map(SyncPacket.offer) }
        let pairs = store.peers.map(\.key) + settling.values.map(\.key)
        let tokens = settling.values.map(\.token) + joining.values.map(\.token) + (token.map { [$0] } ?? [])
        for key in pairs + pairs.map(parting) + store.left.map(\.key) + tokens.map(SyncCipher.invitation) {
            if let message = cipher(key).open(data) { return .message(message, key: key) }
        }
        return nil
    }
    private func parting(_ key: String) -> String {
        if let known = partings[key] { return known }
        let made = SyncCipher.parting(key)
        partings[key] = made
        return made
    }
    // Whether an address is one of the places a machine was written or heard to be, whichever port it came by.
    private func reaches(_ hosts: [String], _ address: Data) -> Bool {
        let name = SyncLink.text(address), machine = SyncLink.machine(address)
        return hosts.contains { SyncLink.split($0).name == name } || hosts.flatMap(addresses(of:)).contains { SyncLink.machine($0) == machine }
    }
    func addresses(of host: String) -> [Data] { resolved[host]?.addresses ?? [] }
    #if TESTS
    func resolvedForTests(_ host: String, _ addresses: [Data]) { resolved[host] = (addresses, now()) }
    func candidatesForTests(_ addresses: [Data]) { candidates = addresses; listedAt = now() }
    #endif
    private struct Target { var id: String; var address: Data; var key: String }
    // Where each machine was written to be, and where it was last heard from.
    private var targets: [Target] {
        var list: [Target] = []
        for peer in store.peers {
            let heard = devices[peer.id].map { [$0.address] } ?? []
            for address in peer.hosts.flatMap(addresses(of:)) + heard where !list.contains(where: { $0.address == address }) {
                list.append(Target(id: peer.id, address: address, key: peer.key))
            }
        }
        return list
    }
    // A machine found on the tailnet is asked to connect, at the address it was found at, with this machine's half
    // of a key. It is connected once a person there accepts and its half comes back.
    func connect(_ id: String) -> Bool {
        guard let entry = found[id], id != store.device else { return false }
        // Only where it answered from, which is in the tailnet. Where it says it is could be anyone.
        let seen = SyncLink.written(entry.address)
        guard !seen.isEmpty else { return false }
        let hosts = [seen]
        let half = SyncCipher.half()
        joining[id] = Joining(name: entry.offer.name, hosts: hosts, token: entry.offer.token, secret: half.secret, half: half.text, deadline: now() + Self.joinLife)
        unanswered = nil
        update()
        return true
    }
    // Only now is there a key for the two: made of the half the asking machine brought and one made here, which it is
    // sent. The machine is connected once it is heard with that key.
    func accept(_ id: String) -> Bool {
        guard let entry = asking[id], let asked = entry.message.half else { return false }
        let own = SyncCipher.half()
        guard let pair = SyncCipher.pair(own.secret, with: asked, token: entry.token, asker: id, accepter: ledger.device) else { return false }
        // What this machine asked of that one stands, should a person there accept it at the same moment.
        asking[id] = nil
        let accepted = Settling(name: entry.message.name, hosts: entry.hosts, address: entry.address, key: pair, token: entry.token, asked: asked, answer: own.text,
                                at: entry.at, deadline: now() + Self.joinLife)
        settling[id] = accepted
        answer(accepted, to: entry.address)
        update()
        return true
    }
    private func answer(_ entry: Settling, to address: Data) {
        let message = SyncMessage(device: ledger.device, name: name, clock: ledger.clock, state: nil, fresh: false, session: false, half: entry.answer)
        send(.message(message, key: SyncCipher.invitation(entry.token)), to: [address])
    }
    // Its key is dropped at once, so nothing it sends is read here, and it is told to drop the key too. It comes back
    // when one of the two asks and a person at the other accepts.
    func remove(_ id: String) {
        if let peer = store.peers.first(where: { $0.id == id }) {
            let heard = devices[id].map { [$0.address] } ?? []
            store.peers = store.peers.filter { $0.id != id }
            part(id, hosts: peer.hosts, at: heard, key: peer.key)
        }
        if let entry = settling[id] { settling[id] = nil; part(id, hosts: entry.hosts, at: [entry.address], key: entry.key) }
        devices[id] = nil; joining[id] = nil; asking[id] = nil
        update()
    }
    // A machine's key is gone from here. What is left of it tells that machine, now and whenever it is heard writing on
    // with the key.
    private func part(_ id: String, hosts: [String], at heard: [Data], key: String, telling now: Bool = true) {
        var all = hosts
        for name in heard.map(SyncLink.written) where !name.isEmpty && !all.contains(name) { all.append(name) }
        let entry = SyncLeft(id: id, hosts: Array(all.prefix(16)), key: parting(key))
        store.left = Array((store.left.filter { $0.key != entry.key } + [entry]).suffix(16))
        guard now else { return }
        var places = heard
        for address in hosts.flatMap(addresses(of:)) where !places.contains(address) { places.append(address) }
        telling[entry.key] = (places, self.now() + Self.eagerLife)
        tell(entry, at: places)
    }
    private func tell(_ entry: SyncLeft, at addresses: [Data]) {
        toldAt[entry.key] = now()
        let message = SyncMessage(device: ledger.device, name: name, clock: ledger.clock, state: nil, fresh: false, session: false, leave: true)
        send(.message(message, key: entry.key), to: addresses)
    }
    // A machine removed here that writes on with the key it still has was not reached then, as when it was off. It is
    // told again.
    private func remind(_ from: Data) {
        let time = now()
        for entry in store.left where time - (toldAt[entry.key] ?? -.infinity) >= 2 && reaches(entry.hosts, from) { tell(entry, at: [from]) }
    }
    // With what is left of a key: the machine it was shared with dropped it, or heard that it was dropped here.
    private func parted(_ message: SyncMessage, key: String, from: Data) {
        let id = message.device, left = store.left
        if left.contains(where: { $0.id == id && $0.key == key }) {
            // It knows, having heard or having removed this machine too.
            store.left = left.filter { $0.key != key }; telling[key] = nil; toldAt[key] = nil
        } else if message.leave == true, store.peers.contains(where: { $0.id == id && parting($0.key) == key }) {
            store.peers = store.peers.filter { $0.id != id }; devices[id] = nil
        } else if message.leave == true, let entry = settling[id], parting(entry.key) == key {
            settling[id] = nil
        } else {
            return
        }
        guard message.leave == true else { return }
        let heard = SyncMessage(device: ledger.device, name: name, clock: ledger.clock, state: nil, fresh: false, session: false, leave: false)
        send(.message(heard, key: key), to: [from])
    }
    // Connected: both machines have the key.
    private func keep(_ peer: SyncPeer) {
        connectedAt[peer.id] = now()
        store.peers = store.peers.filter { $0.id != peer.id } + [peer]
        let left = store.left
        if left.contains(where: { $0.id == peer.id }) { store.left = left.filter { $0.id != peer.id } }
    }
    func takeUnanswered() -> String? {
        defer { unanswered = nil }
        return unanswered
    }
    // Follows the settings, and keeps the machines in touch. Called on every change and once a second.
    func update() {
        guard owner.engine.syncMode != .off else {
            link.close(); failed = false; devices.removeAll(); resolved.removeAll(); helloMs = 0; startedAt = nil
            joining.removeAll(); telling.removeAll(); observed = nil; shared = nil; led.removeAll(); away = false; backAt = nil; missed = nil
            // The device list may stay open, and looks again when sync comes back on.
            found.removeAll(); asking.removeAll(); unanswered = nil; listedAt = -.infinity; probedAt = -.infinity
            // One accepted and not heard yet may have the key.
            for (id, entry) in settling { part(id, hosts: entry.hosts, at: [entry.address], key: entry.key, telling: false) }
            settling.removeAll()
            return
        }
        if Self.system { failed = !link.open() }
        let time = now(), hosts = store.peers.flatMap(\.hosts) + joining.values.flatMap(\.hosts)
        // The source this machine is in when sync comes on, or when the lock screen is left, is where it starts: not a switch.
        if owner.engine.sessionAway() { away = true; backAt = nil }
        else if away, let back = backAt { if time - back >= 1 { away = false; backAt = nil; observed = current()?.id } }
        else if away { backAt = time }
        if observed == nil { observed = current()?.id }
        // Heard as it would have been: during remote sessions it applies to a machine typed on, and waits on one that is
        // not yet, as a host unlocked from the machine that types on it.
        if let message = missed, let state = message.state, owner.syncUsable, !away {
            missed = nil
            if ledger.receive(message, mode: owner.engine.syncMode, inSession: owner.syncInSession, now: time) == .adopt { adopt(state, fresh: false) }
        }
        for host in resolved.keys where !hosts.contains(host) { resolved[host] = nil }
        for host in hosts where !resolving.contains(host) && (resolved[host].map { time - $0.at > 60 } ?? true) { resolve(host) }
        for (id, device) in devices where time - device.heard > 90 { devices[id] = nil }
        for (id, entry) in asking where time - entry.at > Self.askLife { asking[id] = nil }
        for (id, entry) in settling where time > entry.deadline {
            // Not heard with the key in time: it is not connected, and told so should it have the key after all.
            settling[id] = nil; unanswered = entry.name
            part(id, hosts: entry.hosts, at: [entry.address], key: entry.key)
        }
        // A machine just removed is told a few times, until it answers.
        for (key, entry) in telling {
            guard time < entry.until, let left = store.left.first(where: { $0.key == key }) else { telling[key] = nil; continue }
            if time - (toldAt[key] ?? -.infinity) >= 2 { tell(left, at: entry.addresses) }
        }
        let started = startedAt ?? time
        startedAt = started
        // A greeting that was lost is not waited on for long.
        let eager = time - started < Self.eagerLife && store.peers.contains { devices[$0.id] == nil }
        let wall = wallMs()
        if wall < helloMs || wall - helloMs > (eager ? 2000 : 20_000) { helloMs = wall; hello(to: targets) }
        knock()
        if !listOpen, let ends = pairingEnds, time > ends { pairing = false }
        guard pairing else { return }
        for (id, entry) in found where time - entry.at > Self.foundLife { found[id] = nil }
        if time - listedAt > 10 { list() }
        if time - probedAt > 3 { probedAt = time; send(.probe, to: candidates) }
    }
    private func resolve(_ host: String) {
        guard Self.system else { return }
        resolving.insert(host)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = SyncLink.resolve(host)
            DispatchQueue.main.async {
                guard let self else { return }
                self.resolving.remove(host)
                guard self.store.peers.contains(where: { $0.hosts.contains(host) }) || self.joining.values.contains(where: { $0.hosts.contains(host) }) else { return }
                let known = self.addresses(of: host)
                // A name that stops resolving keeps its last addresses.
                self.resolved[host] = (found.isEmpty ? known : found, self.now())
                self.hello(to: self.targets.filter { found.contains($0.address) && !known.contains($0.address) })
                self.knock()
            }
        }
    }
    // The other Macs of the tailnet, to be asked whether their device list is open.
    private func list() {
        guard Self.system, !listing else { return }
        listing = true; listedAt = now()
        let tailnet = tailnet, more = store.probes
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var addresses: [Data] = []
            for address in (tailnet() + more).flatMap(SyncLink.resolve) where !addresses.contains(address) { addresses.append(address) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.listing = false; self.candidates = addresses
                if self.pairing { self.probedAt = self.now(); self.send(.probe, to: addresses) }
            }
        }
    }
    private func send(_ packet: SyncPacket, to addresses: [Data]) {
        guard !addresses.isEmpty else { return }
        if let deliver { deliver(packet, addresses); return }
        var data: Data?, twice = false
        switch packet {
        case .probe: data = Self.probe
        case .offer(let text): data = Data(text.utf8)
        case .message(let message, let key): data = cipher(key).seal(message); twice = message.fresh
        }
        guard let data else { return }
        for address in addresses { link.send(data, to: address) }
        // A lost packet would leave the other machine in the source it was in.
        if twice { DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in for address in addresses { self?.link.send(data, to: address) } } }
    }
    private func transmit(fresh: Bool, session: Bool, greeting: Bool = false, to targets: [Target], state: (String) -> SyncState?) {
        var message = SyncMessage(device: ledger.device, name: name, clock: ledger.clock, state: nil, fresh: fresh, session: session)
        let unheard = greeting ? store.peers.filter { devices[$0.id] == nil }.map(\.id) : []
        var machines: [String] = []
        for target in targets where !machines.contains(target.id) { machines.append(target.id) }
        for id in machines {
            let places = targets.filter { $0.id == id }
            message.state = state(id); message.greet = unheard.contains(id) ? true : nil
            send(.message(message, key: places[0].key), to: places.map(\.address))
        }
    }
    // A machine typing on another keeps saying where it is, for one that notices the typing late, and so does the one
    // typed on, for a switch made there that was lost on its way. One that is not heard is asked to answer.
    private func hello(to targets: [Target]) {
        let ledger = ledger
        transmit(fresh: false, session: owner.syncPublishes && owner.syncInSession, greeting: true, to: targets) { ledger.told($0) }
    }
    // The machines asked from here are asked again until a person there accepts or the time is up.
    private func knock() {
        let time = now()
        for (id, entry) in joining.sorted(by: { $0.key < $1.key }) {
            guard time <= entry.deadline else { joining[id] = nil; unanswered = entry.name; continue }
            var addresses: [Data] = []
            for address in entry.hosts.flatMap(addresses(of:)) where !addresses.contains(address) { addresses.append(address) }
            let message = SyncMessage(device: ledger.device, name: name, clock: ledger.clock, state: nil, fresh: false, session: false, join: localNames(), half: entry.half)
            send(.message(message, key: SyncCipher.invitation(entry.token)), to: addresses)
        }
    }
    func publish(_ source: InputSourceIdentity) {
        let state = ledger.publish(source: source.id, language: source.language, nowMs: wallMs())
        shared = source.id
        transmit(fresh: true, session: owner.syncInSession, to: targets) { _ in state }
    }
    func take(_ packet: SyncPacket, from: Data) {
        let time = now()
        switch packet {
        case .probe:
            // The answer lets a machine ask, so it goes to none but the Macs Tailscale lists. Its range of addresses alone
            // says little: without Tailscale another network may use it.
            guard pairing, let token, listed(from) else { return }
            send(.offer(SyncOffer(id: store.device, name: name, hosts: localNames(), token: token).text), to: [from])
        case .offer(let text):
            guard pairing, let offer = SyncOffer(text: text), offer.id != ledger.device, listed(from) else { return }
            found[offer.id] = Found(offer: offer, address: from, at: time)
        case .message(let message, let key):
            let id = message.device
            guard id != ledger.device else { return }
            if store.peers.contains(where: { $0.id == id && $0.key == key }) {
                receive(message, from: from)
            } else if let entry = settling[id], entry.key == key {
                // It has the key too: connected.
                settling[id] = nil; joining[id] = nil; asking[id] = nil
                keep(SyncPeer(id: id, name: message.name, hosts: entry.hosts, key: key))
                receive(message, from: from)
            } else if message.leave != nil {
                parted(message, key: key, from: from)
            } else if let entry = joining[id], key == SyncCipher.invitation(entry.token), message.join == nil, let half = message.half {
                // A person there accepted, and its half makes the key. It is believed only where it was asked.
                guard reaches(entry.hosts, from), let pair = SyncCipher.pair(entry.secret, with: half, token: entry.token, asker: ledger.device, accepter: id) else { return }
                // Each asked the other and each was accepted, which makes two keys. Both machines keep the one that
                // the machine with the greater ID asked for, while that one still asks.
                if let own = settling[id], ledger.device < id, time - own.at < Self.askLife { joining[id] = nil; return }
                joining[id] = nil; asking[id] = nil; settling[id] = nil
                keep(SyncPeer(id: id, name: message.name, hosts: entry.hosts, key: pair))
                // That machine connects this one when it hears the key, so it is written to until it answers.
                startedAt = time
                let places = targets.filter { $0.key == pair }
                hello(to: places.contains { $0.address == from } ? places : places + [Target(id: id, address: from, key: pair)])
            } else if let entry = settling[id], key == SyncCipher.invitation(entry.token), message.join != nil, message.half == entry.asked {
                // Accepted already, and the answer was lost.
                settling[id]?.at = time
                answer(entry, to: from)
            } else if pairing, let token, key == SyncCipher.invitation(token), let hosts = message.join, let half = message.half, SyncCipher.data(half)?.count == 32 {
                // Listed for a person to accept. Where its message came from is kept too, should it not be reached
                // where it says it is.
                // Not one connected a moment ago: that is what it asked before it was.
                if let connected = connectedAt[id], time - connected < Self.askLife, store.peers.contains(where: { $0.id == id }) { return }
                let seen = SyncLink.written(from)
                let all = Array(hosts.prefix(15)) + (hosts.contains(seen) || seen.isEmpty ? [] : [seen])
                asking[id] = Asking(message: message, hosts: all, address: from, token: token, at: time)
                // Asked from here too: both people asked, and neither is left to accept. Only from where this machine
                // asks it: the token is handed to any machine that looks, and one of them could name another's ID.
                // What was asked from here stays until the two have settled on a key.
                if let own = joining[id], reaches(own.hosts, from) {
                    joining[id]?.deadline = max(own.deadline, time + Self.askLife)
                    _ = accept(id)
                }
            } else {
                remind(from)
            }
        }
    }
    private func listed(_ address: Data) -> Bool {
        let machine = SyncLink.machine(address)
        return candidates.contains { SyncLink.machine($0) == machine }
    }
    // From a machine connected here.
    private func receive(_ message: SyncMessage, from: Data) {
        var peers = store.peers
        guard let index = peers.firstIndex(where: { $0.id == message.device }) else { return }
        if peers[index].name != message.name { peers[index].name = message.name; store.peers = peers }
        let time = now(), known = devices[message.device] != nil
        devices[message.device] = Device(name: message.name, address: from, heard: time)
        let usable = owner.syncUsable
        let verdict = ledger.receive(message, mode: usable ? owner.engine.syncMode : .off, inSession: owner.syncInSession, now: time)
        if !usable, let state = message.state, state.origin == message.device, ledger.newest.map(state.newer(than:)) ?? true,
           missed?.state.map(state.newer(than:)) ?? true { missed = message }
        // One heard again after a while knows where the group is, and one that asks hears that it is heard.
        if !known || message.greet == true { hello(to: targets.filter { $0.address == from }) }
        if verdict == .adopt, let state = message.state { adopt(state, fresh: message.fresh) }
    }
    private func adopt(_ state: SyncState, fresh: Bool) {
        if fresh { heardAt = now() }
        guard let target = owner.syncResolve(state) else { shared = nil; return }
        shared = target.id
        guard let current = current(), current.id != target.id else { return }
        led[target.id] = now()
        select(target, current)
    }
    // Remote input began: the source the controlling machine said it is in applies now.
    func sessionBegan() {
        guard owner.engine.syncMode == .remote, owner.syncUsable, let state = ledger.sessionBegan(now: now()) else { return }
        adopt(state, fresh: true)
    }
    // An app that types on another machine came to the front. Only during remote sessions, that machine starts in this one's source.
    func controllingBegan() {
        guard owner.engine.syncMode == .remote, owner.syncPublishes, let source = current() else { return }
        publish(source)
    }
    // The source this machine settled in, which is not looked at while a switch is on its way. One that a switch from
    // another machine led to is not news, nor one passed on the way when a second switch came before the first landed.
    // Nor is the one this machine starts in, or those the lock screen selects and gives back.
    func observe(_ source: InputSourceIdentity) {
        guard source.id != observed else { return }
        let first = observed == nil
        observed = source.id
        if owner.engine.sessionAway() { away = true; backAt = nil }
        let time = now(), passed = led.removeValue(forKey: source.id).map { time - $0 < Self.landing } ?? false
        if source.id == shared { led.removeAll() }
        guard !first, !away, !passed, !source.id.isEmpty, source.id != shared, owner.syncPublishes, !owner.remoteControlling else { return }
        publish(source)
    }
}

extension AppDelegate {
    // Not while paused or off, and not on the lock screen, which selects its own source.
    var syncUsable: Bool { engine.active && !engine.paused && !engine.sessionAway() }
    var syncInSession: Bool { remoteControlling || remoteControlled }
    var syncPublishes: Bool {
        let mode = engine.syncMode
        return mode != .off && syncUsable && (mode == .always || syncInSession)
    }
    var syncHeardAt: TimeInterval { sync.heardAt }
    func syncSessionBegan() { if engine.syncMode != .off { sync.sessionBegan() } }
    func syncObserved(_ source: InputSourceIdentity) { if engine.syncMode != .off { sync.observe(source) } }
    // The source another machine's state means here: the same one, or else the one last used of its language.
    func syncResolve(_ state: SyncState) -> InputSourceIdentity? {
        let sources = appSourceChoices
        if let same = sources.first(where: { $0.id == state.source }) { return same }
        let remote = InputSourceIdentity(id: state.source, language: state.language)
        if isKorean(remote) { return sourceHistory.mostRecent(sources.filter(isKorean)) }
        if isEnglish(remote) { return sourceHistory.mostRecent(sources.filter(isEnglish)) }
        return sourceHistory.mostRecent(sources.filter { !$0.language.isEmpty && $0.language == state.language })
    }
    // Through the shortcut like the Korean/English key, so that it reaches the app in front. While this Mac's keys go to
    // another machine the source is only selected: a key posted here could go there too.
    func syncSelect(_ target: InputSourceIdentity, from current: InputSourceIdentity) {
        if !remoteControlling, engine.accessibilityTrusted(), let pulse = nativeSwitchPulse(keyCode: engine.target.keyCode, marker: nativePulseMarker) {
            rememberCapsBeforeSwitch()
            _ = switchSource(to: target, from: current, pulse: pulse)
        } else if let source = Self.sourceForID(target.id) {
            _ = TISSelectInputSource(source)
        }
    }
    // While this Mac types on another machine, the Korean/English key goes on from the source both are in. This Mac's
    // own may not follow: a remote desktop app can turn the shortcuts off here.
    var syncBase: InputSourceIdentity? {
        guard syncPublishes, remoteControlling else { return nil }
        return sync.shared.flatMap { id in enabledSources().first { $0.id == id } } ?? logicalSource
    }
    // Korean and English alone, each the one last used.
    func syncToggleTarget(from base: InputSourceIdentity) -> InputSourceIdentity? {
        sourceHistory.mostRecent(enabledSources().filter(isKorean(base) ? isEnglish : isKorean))
    }
    // The Korean/English key, a source's own key, the menu or a command, while this Mac types on another machine: where
    // the switch goes is said at once. What this Mac's own source does then is not looked at.
    func syncAnnounce(_ target: InputSourceIdentity) {
        guard syncPublishes, remoteControlling else { return }
        sync.publish(target)
    }
    func remoteAppActivated(_ app: NSRunningApplication) {
        guard engine.syncMode != .off, app.bundleIdentifier.map(remoteApps.contains) == true else { return }
        sync.controllingBegan()
    }
}

final class SyncSettings: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    // `connect`: a machine on the tailnet with its list open, to be asked with a click. `accept`: one that asks here.
    enum Action { case none, connect, accept }
    // Without a button to press: `waiting` for the other machine to accept, `settling` until it is heard with the key, `paired`.
    enum Stage { case paired, waiting, settling }
    struct Row: Equatable {
        var id: String; var title: String; var detail: String; var heard: Bool; var action = Action.none; var listed = true; var stage = Stage.paired
    }
    unowned let owner: AppDelegate
    let mode = NSPopUpButton()
    let edit = NSButton(title: "기기 설정", target: nil, action: nil)
    let error = NSTextField(labelWithString: "")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 348), styleMask: [.titled], backing: .buffered, defer: false)
    let notice = NSTextField(labelWithString: "")
    let table = NSTableView()
    let remove = NSButton(title: "−", target: nil, action: nil)
    private(set) var rows: [Row] = []
    private var installed = false

    init(owner: AppDelegate) { self.owner = owner; super.init() }
    func install(in panel: NSStackView) {
        mode.addItems(withTitles: SyncMode.allCases.map(\.title)); mode.target = self; mode.action = #selector(changeMode)
        mode.setAccessibilityLabel("Tailscale로 동기화")
        edit.target = self; edit.action = #selector(showSheet); edit.bezelStyle = .rounded
        owner.remoteAppsSettings.build()
        let row = NSStackView(views: [mode, edit, owner.remoteAppsSettings.edit]); row.spacing = 8; row.alignment = .centerY
        error.font = .systemFont(ofSize: 11); error.textColor = .systemOrange; error.isHidden = true
        let section = NSStackView(views: [row, error]); section.orientation = .vertical; section.alignment = .leading; section.spacing = 6
        panel.addArrangedSubview(section)
        buildSheet(); installed = true; refresh(force: true)
    }
    private func buildSheet() {
        window.title = "기기 설정"; window.isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: "기기 설정")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        notice.font = .systemFont(ofSize: 11); notice.textColor = .systemOrange; notice.lineBreakMode = .byTruncatingTail
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("device")); column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil; table.style = .fullWidth; table.rowHeight = 32; table.intercellSpacing = .zero
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false; table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("기기")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let list = NSBox(); list.boxType = .custom; list.titlePosition = .noTitle
        list.cornerRadius = 7; list.borderWidth = 1; list.borderColor = .separatorColor; list.fillColor = .controlBackgroundColor
        list.contentViewMargins = .zero
        scroll.translatesAutoresizingMaskIntoConstraints = false; list.contentView!.addSubview(scroll)
        let hint = NSTextField(labelWithString: "Tailscale 내의 다른 장치에서도 이 창을 열어 페어링합니다.")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor; hint.lineBreakMode = .byTruncatingTail
        remove.target = self; remove.action = #selector(removeDevice); remove.bezelStyle = .rounded; remove.setAccessibilityLabel("선택한 기기 삭제")
        let done = NSButton(title: "완료", target: self, action: #selector(closeSheet)); done.bezelStyle = .rounded; done.keyEquivalent = "\r"
        let content = window.contentView!
        for view in [title, notice, list, hint, remove, done] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: list.contentView!.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: list.contentView!.trailingAnchor, constant: -1),
            scroll.topAnchor.constraint(equalTo: list.contentView!.topAnchor, constant: 1),
            scroll.bottomAnchor.constraint(equalTo: list.contentView!.bottomAnchor, constant: -1),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            list.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 14),
            list.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            hint.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            notice.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 4),
            notice.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            notice.heightAnchor.constraint(equalToConstant: 14),
            done.topAnchor.constraint(equalTo: notice.bottomAnchor, constant: 10),
            remove.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            remove.centerYAnchor.constraint(equalTo: done.centerYAnchor),
            done.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            done.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
        ])
    }
    // The machines connected here, gray when not heard from, then the ones that ask to be connected, the ones accepted
    // here and not heard with the key yet, the ones asked from here and not yet accepted there, and the ones found on
    // the tailnet.
    func deviceRows() -> [Row] {
        let sync = owner.sync, devices = sync.devices
        // One connected that asks again, as after it dropped the key unheard, can still be taken off.
        let paired = Set(sync.store.peers.map(\.id))
        var list = sync.store.peers.filter { sync.joining[$0.id] == nil && sync.asking[$0.id] == nil && sync.settling[$0.id] == nil }.map { peer -> Row in
            let device = devices[peer.id]
            return Row(id: peer.id, title: peer.name, detail: device.map { SyncLink.text($0.address) } ?? "", heard: device != nil,
                       action: device == nil && sync.found[peer.id] != nil ? .connect : .none)
        }
        list += sync.asking.sorted { ($0.value.message.name, $0.key) < ($1.value.message.name, $1.key) }.map {
            Row(id: $0.key, title: $0.value.message.name, detail: "", heard: true, action: .accept, listed: paired.contains($0.key))
        }
        list += sync.settling.filter { sync.asking[$0.key] == nil }.sorted { $0.key < $1.key }.map {
            Row(id: $0.key, title: $0.value.name, detail: "", heard: false, stage: .settling)
        }
        list += sync.joining.filter { sync.asking[$0.key] == nil && sync.settling[$0.key] == nil }.sorted { $0.key < $1.key }.map {
            Row(id: $0.key, title: $0.value.name, detail: "", heard: false, stage: .waiting)
        }
        let others = sync.found.filter { entry in !list.contains { $0.id == entry.key } }
        list += others.sorted { ($0.value.offer.name, $0.key) < ($1.value.offer.name, $1.key) }.map {
            Row(id: $0.key, title: $0.value.offer.name, detail: "", heard: true, action: .connect, listed: false)
        }
        return list
    }
    // Repair calls this every second; a hidden window catches up within a second of being shown.
    func refresh(force: Bool = false) {
        guard installed, force || owner.window?.isVisible == true else { return }
        let trusted = owner.engine.accessibilityTrusted(), current = owner.engine.syncMode
        mode.selectItem(at: SyncMode.allCases.firstIndex(of: current) ?? 0); mode.isEnabled = trusted
        edit.isEnabled = trusted && current != .off
        owner.remoteAppsSettings.refresh()
        let message = owner.sync.failed ? "동기화 포트를 열지 못했습니다." : ""
        if error.stringValue != message { error.stringValue = message; error.isHidden = message.isEmpty }
        guard force || window.isVisible else { return }
        if let name = owner.sync.takeUnanswered() { notice.stringValue = "\(name)에 연결하지 못했습니다." }
        let list = deviceRows()
        if list != rows {
            let selected = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil
            rows = list; table.reloadData()
            if let selected, let row = rows.firstIndex(where: { $0.id == selected }) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        }
        remove.isEnabled = rows.indices.contains(table.selectedRow) && rows[table.selectedRow].listed
    }
    @objc func changeMode() {
        guard SyncMode.allCases.indices.contains(mode.indexOfSelectedItem) else { return }
        owner.engine.defaults.set(SyncMode.allCases[mode.indexOfSelectedItem].rawValue, forKey: "sync")
        owner.sync.update(); refresh(force: true)
    }
    // While the list is open, this machine can be found and asked, and finds the others.
    @objc func showSheet() {
        notice.stringValue = ""
        owner.sync.listOpen = true; owner.sync.update()
        refresh(force: true); owner.window.beginSheet(window)
    }
    @objc func closeSheet() {
        owner.sync.listOpen = false
        owner.window.endSheet(window); window.orderOut(nil)
    }
    // A row's button: a machine found is asked, one that asks is accepted.
    @objc func act(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let row = rows[sender.tag]
        notice.stringValue = ""
        if row.action == .accept ? owner.sync.accept(row.id) : owner.sync.connect(row.id) { show(row.id) }
    }
    private func show(_ id: String) {
        refresh(force: true)
        if let row = rows.firstIndex(where: { $0.id == id }) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); table.scrollRowToVisible(row) }
    }
    @objc func removeDevice() {
        guard rows.indices.contains(table.selectedRow), rows[table.selectedRow].listed else { return }
        owner.sync.remove(rows[table.selectedRow].id); refresh(force: true)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { remove.isEnabled = rows.indices.contains(table.selectedRow) && rows[table.selectedRow].listed }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let entry = rows[row], cell = NSTableCellView()
        let name = NSTextField(labelWithString: entry.title); name.font = .systemFont(ofSize: 12); name.lineBreakMode = .byTruncatingTail
        name.textColor = entry.heard ? .labelColor : .secondaryLabelColor
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.textField = name
        func small(_ title: String) -> NSButton {
            let button = NSButton(title: title, target: nil, action: nil)
            button.bezelStyle = .rounded; button.controlSize = .small; button.font = .systemFont(ofSize: 11); button.lineBreakMode = .byTruncatingTail
            button.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            return button
        }
        func spinner() -> NSView {
            let spinner = NSProgressIndicator(); spinner.style = .spinning; spinner.controlSize = .small; spinner.isIndeterminate = true
            spinner.startAnimation(nil); spinner.setAccessibilityElement(false)
            return spinner
        }
        let trailing: NSView
        if entry.action != .none {
            let title = entry.action == .accept ? "페어링 수락" : "페어링"
            let button = small(title); button.target = self; button.action = #selector(act(_:)); button.tag = row
            button.setAccessibilityLabel("\(entry.title) \(title)")
            // One that asks is waiting on this click.
            if entry.action == .accept {
                let stack = NSStackView(views: [spinner(), button]); stack.spacing = 6; stack.alignment = .centerY
                trailing = stack
            } else { trailing = button }
        } else {
            // What stage the pairing is at, as a button that cannot be pressed: a spinner while it waits, a green check when done.
            let mark: NSView
            if entry.stage == .paired {
                let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
                check.contentTintColor = .systemGreen; check.symbolConfiguration = .init(pointSize: 13, weight: .regular)
                mark = check
            } else { mark = spinner() }
            let title = entry.stage == .paired ? "페어링됨" : entry.stage == .waiting ? "\(entry.title)에서 수락 필요" : "페어링 중"
            let state = small(title); state.isEnabled = false
            let detail = NSTextField(labelWithString: entry.detail); detail.font = .systemFont(ofSize: 11); detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail; detail.isHidden = entry.detail.isEmpty
            let stack = NSStackView(views: [detail, mark, state]); stack.spacing = 6; stack.alignment = .centerY
            stack.setCustomSpacing(10, after: detail)
            trailing = stack
        }
        for view in [name, trailing] { view.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(view) }
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12), name.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            name.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16),
            trailing.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12), trailing.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}

#if TESTS
func runSyncTests() {
    // Messages between machines with the same key, and no others.
    let cipher = SyncCipher("abcde-fghjk"), state = SyncState(clock: 5, origin: "A", source: "com.apple.keylayout.ABC", language: "en")
    let message = SyncMessage(device: "A", name: "Mac", clock: 5, state: state, fresh: true, session: false)
    let sealed = cipher.seal(message)!
    precondition(cipher.open(sealed) == message && SyncCipher("abcde-fghjx").open(sealed) == nil)
    var bent = sealed; bent[bent.count - 1] ^= 1
    precondition(cipher.open(bent) == nil && cipher.open(Data([1, 2, 3])) == nil && cipher.seal(message) != sealed, "A changed or short message is dropped")
    let secret = SyncCipher.random(16)
    precondition(secret.count == 22 && secret != SyncCipher.random(16) && SyncCipher.random(32).count == 43 && !secret.contains("=") && !secret.contains("/"))

    // The newest switch wins, whichever order the two arrive in.
    func heard(_ state: SyncState, from device: String, fresh: Bool = true, session: Bool = false) -> SyncMessage {
        SyncMessage(device: device, name: device, clock: state.clock, state: state, fresh: fresh, session: session)
    }
    var a = SyncLedger(device: "A", nowMs: 1000), b = SyncLedger(device: "B", nowMs: 900), c = SyncLedger(device: "C", nowMs: 1000)
    let first = a.publish(source: "ko", language: "ko", nowMs: 1000)
    precondition(first.clock == 1001 && b.receive(heard(first, from: "A"), mode: .always, inSession: false, now: 0) == .adopt)
    precondition(b.receive(heard(first, from: "A"), mode: .always, inSession: false, now: 0) == .ignore, "The same switch again, as each is sent twice")
    let second = b.publish(source: "en", language: "en", nowMs: 950)
    precondition(second.clock > first.clock, "A switch made after hearing another is newer whatever this machine's clock says")
    precondition(c.receive(heard(second, from: "B"), mode: .always, inSession: false, now: 0) == .adopt
        && c.receive(heard(first, from: "A"), mode: .always, inSession: false, now: 0) == .ignore && c.newest == second, "The older one arriving late")
    precondition(a.receive(heard(second, from: "B"), mode: .always, inSession: false, now: 0) == .adopt && a.newest == second)
    // Two at the same moment: every machine keeps the same one.
    var d = SyncLedger(device: "D", nowMs: 5000), e = SyncLedger(device: "E", nowMs: 5000)
    let fromD = d.publish(source: "ko", language: "ko", nowMs: 5000), fromE = e.publish(source: "en", language: "en", nowMs: 5000)
    precondition(fromD.clock == fromE.clock && d.receive(heard(fromE, from: "E"), mode: .always, inSession: false, now: 0) == .adopt
        && e.receive(heard(fromD, from: "D"), mode: .always, inSession: false, now: 0) == .ignore && d.newest == e.newest)
    // A switch is heard from the machine that made it. Another machine does not pass it on, and is not heard if it does.
    var third = SyncLedger(device: "T", nowMs: 5000)
    precondition(third.receive(heard(fromE, from: "D"), mode: .always, inSession: false, now: 0) == .ignore && third.newest == nil && third.clock >= fromE.clock)
    precondition(d.told("E") == fromE && e.told("D") == fromE && e.told("T") == fromE && third.told("D") == nil, "Its own, or the one it is told's")
    precondition(d.told("T") == nil, "Not a third machine's, nor its own older one: that would take the machine told where neither of the others is")
    // Its own switch said back by another machine is nothing new, unless it has forgotten it, as after it started again.
    precondition(e.receive(heard(fromE, from: "D"), mode: .always, inSession: false, now: 0) == .ignore)
    var restarted = SyncLedger(device: "E", nowMs: 1000)
    precondition(restarted.receive(heard(fromE, from: "D", fresh: false), mode: .always, inSession: false, now: 0) == .adopt && restarted.newest == fromE && restarted.told("D") == fromE)
    // What a machine says now and then brings one that missed a switch up to date.
    var late = SyncLedger(device: "L", nowMs: 9000)
    precondition(late.receive(heard(second, from: "B", fresh: false), mode: .always, inSession: false, now: 0) == .adopt && late.clock >= second.clock)
    precondition(late.receive(SyncMessage(device: "B", name: "B", clock: 20_000, state: nil, fresh: false, session: false), mode: .always, inSession: false, now: 0) == .ignore
        && late.clock == 20_000)
    // During remote sessions only: a session's switches, on the machines of the session.
    var host = SyncLedger(device: "H", nowMs: 1000), idle = SyncLedger(device: "I", nowMs: 1000)
    let entered = a.publish(source: "ko", language: "ko", nowMs: 2000)
    precondition(host.receive(heard(entered, from: "A"), mode: .remote, inSession: true, now: 0) == .ignore, "A switch made outside a session")
    precondition(host.receive(heard(entered, from: "A", fresh: false), mode: .remote, inSession: true, now: 0) == .ignore)
    precondition(host.receive(heard(entered, from: "A", fresh: false, session: true), mode: .remote, inSession: true, now: 0) == .adopt, "Said again by the machine typing here")
    let typed = a.publish(source: "en", language: "en", nowMs: 2100)
    precondition(host.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: true, now: 0) == .adopt)
    precondition(idle.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: false, now: 10) == .hold && idle.newest == nil, "A machine outside the session")
    precondition(idle.sessionBegan(now: 45) == nil, "Held only for a while")
    _ = idle.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: false, now: 10)
    precondition(idle.receive(heard(typed, from: "A", fresh: false, session: true), mode: .remote, inSession: false, now: 35) == .hold
        && idle.sessionBegan(now: 45) == typed, "Said again, it waits on")
    var entering = SyncLedger(device: "N", nowMs: 1000)
    _ = entering.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: false, now: 10)
    precondition(entering.sessionBegan(now: 11) == typed && entering.newest == typed && entering.sessionBegan(now: 11.1) == nil, "The switch sent on the way in applies with the first remote input")
    // An older switch that comes late does not take the place of the newer one waiting.
    var waiting = SyncLedger(device: "W", nowMs: 1000)
    _ = waiting.receive(heard(typed, from: "A", session: true), mode: .remote, inSession: false, now: 10)
    precondition(waiting.receive(heard(entered, from: "A", fresh: false, session: true), mode: .remote, inSession: false, now: 11) == .ignore
        && waiting.sessionBegan(now: 12) == typed)
    var locked = SyncLedger(device: "K", nowMs: 1000)
    precondition(locked.receive(heard(typed, from: "A", session: true), mode: .off, inSession: true, now: 0) == .ignore && locked.newest == nil, "Not taken on the lock screen")

    // Written addresses, IPv4 as IPv6 holds it.
    let v4 = SyncLink.resolve("192.0.2.7"), v6 = SyncLink.resolve("2001:db8::7")
    precondition(v4.count == 1 && SyncLink.text(v4[0]) == "192.0.2.7" && v6.count == 1 && SyncLink.text(v6[0]) == "2001:db8::7")
    precondition(SyncLink.machine(v4[0]) != SyncLink.machine(v6[0]) && SyncLink.machine(v4[0]).count == 16)
    let forwarded = SyncLink.resolve("192.0.2.7:4000"), bracketed = SyncLink.resolve("[2001:db8::7]:4000")
    precondition(forwarded.count == 1 && forwarded != v4 && SyncLink.machine(forwarded[0]) == SyncLink.machine(v4[0]) && SyncLink.text(forwarded[0]) == "192.0.2.7"
        && bracketed.count == 1 && bracketed != v6 && SyncLink.machine(bracketed[0]) == SyncLink.machine(v6[0]), "A port of its own")
    precondition(SyncLink.split("mac.local") == ("mac.local", SyncLink.port) && SyncLink.split("mac.local:70000") == ("mac.local:70000", SyncLink.port))

    // Two machines, each with its own sources.
    Sync.system = false
    let korean = InputSourceIdentity(id: "com.apple.inputmethod.Korean.2SetKorean", language: "ko"),
        abc = InputSourceIdentity(id: "com.apple.keylayout.ABC", language: "en"), us = InputSourceIdentity(id: "com.apple.keylayout.US", language: "en"),
        japanese = InputSourceIdentity(id: "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", language: "ja")
    final class Machine {
        let defaults: UserDefaults, name: String, engine: Engine, delegate: AppDelegate
        struct Sent {
            var packet: SyncPacket, to: [Data]
            var message: SyncMessage { if case .message(let message, _) = packet { return message } else { preconditionFailure("Not a message") } }
            var key: String? { if case .message(_, let key) = packet { return key } else { return nil } }
        }
        var source: InputSourceIdentity, selected: [String] = [], sent: [Sent] = []
        var sync: Sync { delegate.sync }
        var id: String { delegate.sync.ledger.device }
        var peers: [SyncPeer] { delegate.sync.store.peers }
        var front = false, time: TimeInterval = 1000, wall: UInt64 = 1_800_000_000_000
        let address: Data
        init(_ label: String, at host: String, sources: [InputSourceIdentity], mode: SyncMode, device: String? = nil) {
            address = SyncLink.resolve(host)[0]
            name = "io.gksdud.sync-tests.\(label).\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: name)!
            if let device { defaults.set(device, forKey: "sync.device") }
            engine = Engine(defaults: defaults, discover: { [] })
            engine.accessibilityTrusted = { true }; engine.sessionAway = { false }
            delegate = AppDelegate(engine: engine)
            defaults.set(true, forKey: "active"); defaults.set(mode.rawValue, forKey: "sync")
            source = sources[0]
            delegate.sourceCache = (list: sources, layouts: Set(sources.filter { $0.language == "en" }.map(\.id)))
            delegate.remoteFront = { [unowned self] in self.front }
            delegate.sync.current = { [unowned self] in self.source }
            delegate.sync.now = { [unowned self] in self.time }
            delegate.sync.wallMs = { [unowned self] in self.wall }
            delegate.sync.select = { [unowned self] target, _ in self.selected.append(target.id); self.source = target; self.delegate.sync.observe(target) }
            delegate.sync.deliver = { [unowned self] packet, targets in self.sent.append(Sent(packet: packet, to: targets)) }
            delegate.sync.localNames = { [host] }
            delegate.sync.update()
        }
        deinit { defaults.removePersistentDomain(forName: name) }
        func change(_ target: InputSourceIdentity) { source = target; delegate.sync.observe(target) }
    }
    let addressC = SyncLink.resolve("192.0.2.3")[0]
    // What one machine sent since the last time, as far as it went to the other.
    func pass(_ from: Machine, to: Machine) {
        let sent = from.sent; from.sent = []
        for item in sent where item.to.contains(to.address) { to.sync.take(item.packet, from: from.address) }
    }
    func spread(_ from: Machine, to machines: [Machine]) {
        let sent = from.sent; from.sent = []
        for item in sent { for machine in machines where item.to.contains(machine.address) { machine.sync.take(item.packet, from: from.address) } }
    }
    // Probes and offers aside, which go out whenever a device list is open.
    func quiet(_ machine: Machine) { machine.sent.removeAll { if case .message = $0.packet { return false } else { return true } } }
    // What a machine with its list open hands the one at this address.
    func offer(of host: Machine, to address: Data) -> SyncOffer {
        host.sync.candidatesForTests([address]); host.sent = []
        host.sync.take(.probe, from: address)
        guard host.sent.count == 1, host.sent[0].to == [address], case .offer(let text) = host.sent[0].packet, let offer = SyncOffer(text: text) else { preconditionFailure("Answered with an offer") }
        host.sent = []
        return offer
    }
    // With the device list open on both, one machine finds the other and asks with its half of a key. Nothing comes of
    // it until a person accepts there: then the other half comes back, and each is connected once it hears the other
    // with the key.
    func connect(_ joiner: Machine, to host: Machine) {
        joiner.sync.pairing = true; host.sync.pairing = true
        let offer = offer(of: host, to: joiner.address)
        joiner.sync.candidatesForTests([host.address]); joiner.sync.take(.offer(offer.text), from: host.address)
        for name in offer.hosts { joiner.sync.resolvedForTests(name, [host.address]) }
        precondition(joiner.sync.connect(host.id) && joiner.sync.joining[host.id] != nil)
        quiet(joiner)
        let ask = joiner.sent.last!
        precondition(ask.to == [host.address] && ask.key == SyncCipher.invitation(offer.token) && ask.message.join == joiner.sync.localNames()
            && ask.message.half?.count == 43 && ask.message.state == nil)
        pass(joiner, to: host)
        precondition(host.sent.isEmpty && host.sync.asking[joiner.id]?.message.half == ask.message.half && host.sync.settling.isEmpty
            && !host.peers.contains { $0.id == joiner.id }, "Listed, not let in, and no key anywhere")
        precondition(host.sync.accept(joiner.id) && host.sync.asking.isEmpty && !host.sync.accept(joiner.id)); quiet(host)
        precondition(host.sent.count == 1 && host.sent[0].to == [joiner.address] && host.sent[0].key == SyncCipher.invitation(offer.token)
            && host.sent[0].message.half?.count == 43 && host.sent[0].message.half != ask.message.half && host.sent[0].message.state == nil
            && host.sync.settling[joiner.id] != nil && !host.peers.contains { $0.id == joiner.id }, "Its half goes back, and it is connected once the other is heard with the key")
        pass(host, to: joiner); quiet(joiner)
        guard let made = joiner.peers.last, made.id == host.id, made.key.count == 43 else { preconditionFailure("The key, made of the two halves") }
        precondition(joiner.sync.joining.isEmpty && joiner.sent.count == 1 && joiner.sent[0].to == [host.address] && joiner.sent[0].key == made.key && joiner.sent[0].message.greet == true)
        pass(joiner, to: host); quiet(host)
        precondition(host.sync.settling.isEmpty && host.peers.last?.id == joiner.id && host.peers.last?.key == made.key && host.sent.count == 1 && host.sent[0].key == made.key)
        pass(host, to: joiner); quiet(joiner); pass(joiner, to: host); quiet(host)
        precondition(host.sent.isEmpty && made == SyncPeer(id: host.id, name: host.sync.name, hosts: offer.hosts, key: made.key)
            && joiner.sync.devices[host.id] != nil && host.sync.devices[joiner.id] != nil, "Asked once, accepted once")
        joiner.sync.pairing = false; host.sync.pairing = false; joiner.sent = []; host.sent = []
    }
    let one = Machine("one", at: "192.0.2.1", sources: [korean, abc, japanese], mode: .always), two = Machine("two", at: "192.0.2.2", sources: [korean, us], mode: .always)
    precondition(one.delegate.sync.shared == nil && one.sent.isEmpty, "Nothing goes out with no machine known")
    // A machine that was not added is not heard, whatever it seals with.
    one.sync.take(.message(SyncMessage(device: two.id, name: "two", clock: 1, state: nil, fresh: false, session: false), key: "none"), from: two.address)
    one.sync.take(.message(SyncMessage(device: "other", name: "other", clock: 1, state: nil, fresh: false, session: false, join: ["192.0.2.8"], half: SyncCipher.half().text),
                           key: SyncCipher.invitation("guess")), from: addressC)
    precondition(one.sent.isEmpty && one.sync.devices.isEmpty && one.peers.isEmpty && one.sync.asking.isEmpty)
    one.sync.pairing = true
    let own = offer(of: one, to: one.address)
    precondition(own.token.count == 22 && own.hosts == ["192.0.2.1"])
    one.sync.take(.offer(own.text), from: one.address)
    precondition(one.sync.found.isEmpty && !one.sync.connect(one.id), "Its own offer")
    one.sync.pairing = false
    // Two asks one.
    connect(two, to: one)
    let pair = two.peers[0].key
    precondition(one.sync.devices.count == 1 && two.peers == [SyncPeer(id: one.id, name: one.sync.name, hosts: ["192.0.2.1"], key: pair)]
        && one.peers == [SyncPeer(id: two.id, name: two.sync.name, hosts: ["192.0.2.2"], key: pair)], "A key of their own")
    one.change(abc)
    precondition(one.sent.count == 1 && one.sent[0].message.fresh && one.sent[0].message.state?.source == abc.id && one.delegate.sync.shared == abc.id)
    pass(one, to: two)
    precondition(two.selected == [us.id] && two.sent.isEmpty && two.delegate.sync.shared == us.id, "Its own English, and the switch that follows is not sent back")
    two.change(us); precondition(two.sent.isEmpty, "The same source seen again")
    one.change(japanese); pass(one, to: two)
    precondition(two.selected == [us.id] && two.delegate.sync.shared == nil, "A language this machine has no source for")
    two.change(korean); pass(two, to: one)
    precondition(one.selected == [korean.id] && one.source == korean)
    // A switch made here right after one that came from another machine is news all the same.
    one.change(abc); pass(one, to: two)
    precondition(two.selected == [us.id, us.id] && two.sent.isEmpty)
    two.change(korean)
    precondition(two.sent.count == 1 && two.sent[0].message.state?.source == korean.id)
    pass(two, to: one); precondition(one.selected == [korean.id, korean.id])
    // Paused, off or on the lock screen, nothing is sent or taken.
    two.engine.paused = true; two.change(us); precondition(two.sent.isEmpty); two.engine.paused = false
    two.engine.sessionAway = { true }; one.change(abc); pass(one, to: two); one.change(korean); pass(one, to: two)
    precondition(two.source == us && two.selected.count == 2 && two.sent.isEmpty, "The lock screen keeps its source")
    // Back from it, the newest switch it missed applies.
    two.engine.sessionAway = { false }; two.sync.update()
    precondition(two.source == korean && two.selected == [us.id, us.id, korean.id] && two.sent.isEmpty && two.sync.shared == korean.id)
    // A third machine connected to two alone hears two's switches, and none of one's through two.
    let three = Machine("three", at: "192.0.2.3", sources: [abc, korean], mode: .always)
    connect(three, to: two)
    precondition(three.source == abc && three.selected.isEmpty && three.sync.ledger.newest == nil, "Two is where one switched it to, which is one's to tell: three stays until a switch")
    one.change(abc); pass(one, to: two)
    precondition(two.source == us && two.sent.isEmpty, "Taken, and passed on to nobody")
    // Nor with what it says now and then: one hears its own newest switch, and three none, two's own being older.
    two.wall += 30_000; two.sync.update()
    precondition(two.sent.count == 2 && two.sent.first { $0.to == [three.address] }.map { $0.message.state == nil } == true
        && two.sent.first { $0.to == [one.address] }?.message.state?.origin == one.id)
    pass(two, to: three)
    precondition(three.source == abc && three.selected.isEmpty && three.sent.isEmpty)
    two.change(korean); precondition(two.sent.count == 2, "Its own switch goes to both")
    spread(two, to: [one, three]); two.change(us); spread(two, to: [one, three])
    precondition(three.source == abc && one.source == abc && three.selected == [korean.id, abc.id] && one.sent.isEmpty && three.sent.isEmpty)
    // Removed on two: its key is dropped there at once, and three is told to drop it too.
    let shared = two.peers[1].key, rest = SyncCipher.parting(shared)
    precondition(rest.count == 43 && rest != shared && SyncCipher(rest).open(SyncCipher(shared).seal(message)!) == nil, "What is left of a key reads nothing sealed with it")
    two.sync.remove(three.id)
    precondition(two.peers.map(\.id) == [one.id] && two.sync.devices.count == 1 && two.sync.store.left == [SyncLeft(id: three.id, hosts: ["192.0.2.3"], key: rest)]
        && two.sent.count == 1 && two.sent[0].to == [three.address] && two.sent[0].key == rest && two.sent[0].message.leave == true && two.sent[0].message.state == nil)
    // Told so with any other key, or by another machine, three keeps it.
    three.sync.take(.message(two.sent[0].message, key: SyncCipher.parting("another")), from: two.address)
    three.sync.take(.message(SyncMessage(device: one.id, name: "one", clock: 1, state: nil, fresh: false, session: false, leave: true), key: rest), from: one.address)
    precondition(three.peers.count == 1 && three.sent.isEmpty)
    // That was lost, as when three is off: what it sends on with the key is not read on two, and it is told again.
    two.sent = []
    three.change(korean); pass(three, to: two)
    precondition(two.source == us && two.sent.isEmpty && two.sync.devices.count == 1, "Not read, and it was told a moment ago")
    two.time += 2; three.change(abc); pass(three, to: two)
    precondition(two.source == us && two.sent.count == 1 && two.sent[0].to == [three.address] && two.sent[0].key == rest && two.sent[0].message.leave == true)
    pass(two, to: three)
    precondition(three.peers.isEmpty && three.sync.devices.isEmpty && three.sync.store.left.isEmpty
        && three.sent.count == 1 && three.sent[0].to == [two.address] && three.sent[0].key == rest && three.sent[0].message.leave == false, "Gone there too, and it says so")
    pass(three, to: two)
    precondition(two.sync.store.left.isEmpty && two.sent.isEmpty, "Heard, there is nothing left of the key")
    three.change(korean); precondition(three.sent.isEmpty, "Nobody to tell")
    two.time += 30; two.sync.update(); precondition(two.sent.isEmpty)
    two.change(korean); precondition(two.sent.count == 1 && two.sent[0].to == [one.address]); pass(two, to: one)
    // Either asks again, and a person at the other accepts.
    connect(three, to: two)
    precondition(three.peers.count == 1 && two.peers.count == 2 && two.peers[1].key != shared)
    // Removed while both are on, it is gone on both at once.
    two.sync.remove(three.id); pass(two, to: three); pass(three, to: two)
    precondition(three.peers.isEmpty && two.peers.count == 1 && two.sync.store.left.isEmpty && two.sent.isEmpty && three.sent.isEmpty)
    // Told a few times while it does not answer, then only when it is heard writing with the key.
    connect(two, to: three)
    precondition(three.peers.count == 1 && two.peers.count == 2 && three.peers[0].key == two.peers[1].key && two.peers[1].key != pair, "Asked from either one")
    three.sync.remove(two.id); three.sent = []
    three.time += 1; three.sync.update(); precondition(three.sent.isEmpty)
    three.time += 1; three.sync.update()
    precondition(three.sent.count == 1 && three.sent[0].message.leave == true && three.sent[0].to == [two.address])
    three.sent = []; three.time += Sync.eagerLife; three.sync.update(); three.time += 5; three.sync.update()
    precondition(three.sent.isEmpty && three.sync.store.left.count == 1)
    // Removed on the other in the meantime: each hears that the other knows.
    two.sync.remove(three.id); pass(two, to: three)
    precondition(three.sync.store.left.isEmpty && three.sent.count == 1 && three.sent[0].message.leave == false)
    pass(three, to: two); precondition(two.sync.store.left.isEmpty && two.sent.isEmpty && two.peers.count == 1 && three.peers.isEmpty)
    // Connected again, nothing is left of the key before.
    three.sync.remove(two.id); connect(three, to: two); two.sync.remove(three.id); two.sent = []
    precondition(two.sync.store.left.count == 1 && three.peers.count == 1)
    three.sync.remove(two.id); three.sent = []
    connect(two, to: three)
    precondition(two.sync.store.left.isEmpty && three.sync.store.left.isEmpty && two.peers.count == 2 && three.peers.count == 1)
    two.sync.remove(three.id); pass(two, to: three); pass(three, to: two)

    // During remote sessions only.
    let client = Machine("client", at: "192.0.2.1", sources: [korean, abc], mode: .remote), server = Machine("server", at: "192.0.2.2", sources: [korean, abc], mode: .remote)
    connect(server, to: client)
    client.change(abc); precondition(client.sent.isEmpty && !client.delegate.syncPublishes, "This Mac's own switches stay here")
    // The remote desktop app comes to the front: the other machine starts in this one's source.
    client.front = true; client.delegate.sync.controllingBegan()
    precondition(client.sent.count == 1 && client.sent[0].message.session && client.sent[0].message.state?.source == abc.id)
    pass(client, to: server)
    precondition(server.selected.isEmpty, "Not before it is typed on")
    server.delegate.remoteControlled = true; server.delegate.syncSessionBegan()
    precondition(server.selected == [abc.id])
    // The Korean/English key there goes on from the source both are in, though this Mac's own stayed.
    precondition(client.delegate.syncBase == abc && client.delegate.syncToggleTarget(from: abc) == korean)
    client.delegate.syncAnnounce(korean); pass(client, to: server)
    precondition(server.selected == [abc.id, korean.id] && client.delegate.syncBase == korean && client.delegate.syncToggleTarget(from: korean) == abc)
    client.change(abc); precondition(client.sent.isEmpty && client.delegate.syncBase == korean, "While its keys go elsewhere, this Mac's own source is not news")
    client.change(korean)
    // A source chosen on the machine being typed on comes back.
    server.change(abc); pass(server, to: client)
    precondition(client.selected == [abc.id] && client.delegate.syncBase == abc)
    // Where it is goes out again now and then, marked as typing there, as in the answer to a machine it accepts.
    client.sent = []; client.sync.pairing = true
    // A machine that is only its messages: it asks with its half, and has the key once it hears the other half.
    struct Asked { var packet: SyncPacket; var secret: Curve25519.KeyAgreement.PrivateKey; var token: String }
    func asks(_ device: String, at hosts: [String], of host: Machine, from address: Data, token: String? = nil) -> Asked {
        let token = token ?? offer(of: host, to: address).token, half = SyncCipher.half()
        let packet = SyncPacket.message(SyncMessage(device: device, name: device, clock: 1, state: nil, fresh: false, session: false, join: hosts, half: half.text), key: SyncCipher.invitation(token))
        host.sync.take(packet, from: address)
        return Asked(packet: packet, secret: half.secret, token: token)
    }
    func key(of asked: Asked, device: String, with host: Machine) -> String {
        guard let half = host.sent.last?.message.half, let pair = SyncCipher.pair(asked.secret, with: half, token: asked.token, asker: device, accepter: host.id) else { preconditionFailure("The other half") }
        return pair
    }
    func hears(_ device: String, key: String, on host: Machine, from address: Data) {
        host.sync.take(.message(SyncMessage(device: device, name: device, clock: 1, state: nil, fresh: false, session: false, greet: true), key: key), from: address)
    }
    let asked = asks("late", at: ["192.0.2.3"], of: client, from: addressC)
    precondition(client.sent.isEmpty && client.sync.asking["late"] != nil && client.peers.count == 1)
    precondition(client.sync.accept("late")); quiet(client)
    precondition(client.sent.count == 1 && client.sent[0].to == [addressC] && client.sent[0].key == SyncCipher.invitation(asked.token) && client.sent[0].message.state == nil
        && client.peers.count == 1)
    // Its answer lost, the machine asks again and hears the same again, with nobody asked a second time.
    let answered = client.sent[0].message.half
    client.sent = []; client.sync.take(asked.packet, from: addressC)
    precondition(client.sent.count == 1 && client.sent[0].message.half == answered && client.sync.asking.isEmpty && client.peers.count == 1 && client.sync.settling.count == 1)
    // Heard with the key, it is connected and greeted, marked as typing there. Where this machine is now is where the
    // server switched it to since, which is the server's to tell: nothing older is said in its place.
    let lateKey = key(of: asked, device: "late", with: client)
    client.sent = []; hears("late", key: lateKey, on: client, from: addressC)
    precondition(client.peers.count == 2 && client.peers[1].key == lateKey && client.sync.settling.isEmpty
        && client.sent.count == 1 && client.sent[0].to == [addressC] && client.sent[0].key == lateKey && client.sent[0].message.session && !client.sent[0].message.fresh
        && client.sent[0].message.state == nil)
    client.front = false
    precondition(client.delegate.syncBase == nil)
    let askedLater = asks("later", at: ["192.0.2.4:4000"], of: client, from: SyncLink.resolve("192.0.2.5:4000")[0])
    precondition(client.sync.accept("later")); quiet(client)
    let laterKey = key(of: askedLater, device: "later", with: client)
    client.sent = []; hears("later", key: laterKey, on: client, from: SyncLink.resolve("192.0.2.5:4000")[0])
    precondition(client.sent.count == 1 && !client.sent[0].message.session, "No longer typing there")
    precondition(client.delegate.sync.store.peers.last?.hosts == ["192.0.2.4:4000", "192.0.2.5:4000"], "Where it says it is, and where it was heard from")
    client.sync.pairing = false
    // A switch made on the machine typed on that was lost on its way: what that machine says now and then brings the
    // other up to date, as part of the session.
    client.front = true; client.sent = []; server.sent = []
    let before = server.source, there = before.id == korean.id ? abc : korean
    server.change(there); precondition(server.sent.count == 1 && server.sent[0].message.session); server.sent = []
    precondition(client.delegate.syncBase == before)
    server.wall += 30_000; server.sync.update()
    precondition(server.sent.contains { !$0.message.fresh && $0.message.session && $0.message.state?.source == there.id })
    pass(server, to: client); precondition(client.delegate.syncBase == there, "Heard late")
    client.front = false; client.sent = []
    server.delegate.remoteControlled = false; server.change(before)
    precondition(server.sent.isEmpty, "The session over")
    server.wall += 30_000; server.sync.update()
    precondition(!server.sent.contains { $0.message.session }, "Nor said as part of one")
    server.sent = []
    // A host on its lock screen when the machine typing on it comes in: unlocked from there, it starts in that
    // machine's source, as one that was not locked does.
    let visitor = Machine("visitor", at: "192.0.2.51", sources: [korean, abc], mode: .remote), kept = Machine("kept", at: "192.0.2.52", sources: [korean, abc], mode: .remote)
    connect(kept, to: visitor); visitor.sent = []; kept.sent = []
    kept.engine.sessionAway = { true }; kept.sync.update()
    visitor.source = abc; visitor.front = true; visitor.delegate.sync.controllingBegan(); pass(visitor, to: kept)
    kept.delegate.remoteControlled = true; kept.delegate.syncSessionBegan()
    precondition(kept.selected.isEmpty, "Not on the lock screen")
    kept.engine.sessionAway = { false }; kept.sync.update(); kept.time += 1; kept.sync.update()
    precondition(kept.selected == [abc.id] && kept.sync.shared == abc.id, "Back from it")
    // Unlocked with nothing seen of the typing yet, it waits for that.
    kept.delegate.remoteControlled = false; kept.engine.sessionAway = { true }; kept.sync.update()
    visitor.delegate.syncAnnounce(korean); pass(visitor, to: kept)
    kept.engine.sessionAway = { false }; kept.sync.update(); kept.time += 1; kept.sync.update()
    precondition(kept.selected == [abc.id])
    kept.delegate.remoteControlled = true; kept.delegate.syncSessionBegan()
    precondition(kept.selected == [abc.id, korean.id])
    visitor.front = false; kept.delegate.remoteControlled = false
    // A machine is asked only while this one's list is open, and let in only by a person.
    let door = Machine("door", at: "192.0.2.1", sources: [korean, abc], mode: .always), guest = Machine("guest", at: "192.0.2.2", sources: [korean, abc], mode: .always)
    door.sync.pairing = true
    let ticket = offer(of: door, to: guest.address)
    precondition(offer(of: door, to: addressC).token == ticket.token, "The same token while the list stays open")
    _ = asks("guest", at: ["192.0.2.2"], of: door, from: guest.address, token: ticket.token)
    precondition(door.sync.asking.count == 1 && door.peers.isEmpty)
    // One that stops asking is no longer listed.
    door.time += Sync.askLife + 1; door.sync.update()
    precondition(door.sync.asking.isEmpty && !door.sync.accept("guest") && door.peers.isEmpty)
    // The list closed, nobody is listed, and the token handed out ends with it.
    _ = asks("guest", at: ["192.0.2.2"], of: door, from: guest.address, token: ticket.token)
    door.sync.pairing = false
    precondition(door.sync.asking.isEmpty && !door.sync.accept("guest"))
    _ = asks("guest", at: ["192.0.2.2"], of: door, from: guest.address, token: ticket.token)
    door.sync.pairing = true
    _ = asks("guest", at: ["192.0.2.2"], of: door, from: guest.address, token: ticket.token)
    precondition(door.sync.asking.isEmpty && door.peers.isEmpty && offer(of: door, to: guest.address).token != ticket.token)
    door.sync.pairing = false; door.sent = []
    // One accepted that is never heard with the key is not connected. Should it have the key after all, it is told to
    // drop it the next time it writes.
    door.sync.pairing = true
    let silent = asks("silent", at: ["192.0.2.9"], of: door, from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.sync.accept("silent")); quiet(door)
    let unheard = key(of: silent, device: "silent", with: door)
    door.sync.pairing = false; door.sent = []
    door.time += Sync.joinLife; door.sync.update(); precondition(door.sync.settling.count == 1 && door.peers.isEmpty)
    door.time += 1; door.sync.update()
    precondition(door.sync.settling.isEmpty && door.peers.isEmpty && door.sync.takeUnanswered() == "silent" && door.sync.takeUnanswered() == nil
        && door.sync.store.left == [SyncLeft(id: "silent", hosts: ["192.0.2.9"], key: SyncCipher.parting(unheard))])
    door.sent = []; door.time += 3; hears("silent", key: unheard, on: door, from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.peers.isEmpty && door.sync.devices.isEmpty && door.sent.count == 1 && door.sent[0].message.leave == true && door.sent[0].key == SyncCipher.parting(unheard))
    door.sync.take(.message(SyncMessage(device: "silent", name: "silent", clock: 1, state: nil, fresh: false, session: false, leave: false), key: SyncCipher.parting(unheard)),
                   from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.sync.store.left.isEmpty)
    // Removed before it is heard with the key, the same.
    door.sync.pairing = true
    let dropped = asks("dropped", at: ["192.0.2.9"], of: door, from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.sync.accept("dropped")); quiet(door)
    let gone = key(of: dropped, device: "dropped", with: door)
    door.sync.pairing = false; door.sync.remove("dropped"); door.sent = []
    door.time += 3; hears("dropped", key: gone, on: door, from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.peers.isEmpty && door.sync.settling.isEmpty && door.sent.count == 1 && door.sent[0].message.leave == true)
    door.sync.take(.message(SyncMessage(device: "dropped", name: "dropped", clock: 1, state: nil, fresh: false, session: false, leave: true), key: SyncCipher.parting(gone)),
                   from: SyncLink.resolve("192.0.2.9")[0])
    precondition(door.sync.store.left.isEmpty); door.sent = []
    // Removed, a machine is not read any more.
    connect(guest, to: door)
    door.sync.remove(guest.id); door.sent = []
    guest.change(abc); pass(guest, to: door)
    precondition(door.source == korean && door.sent.isEmpty && door.sync.devices.isEmpty && door.peers.isEmpty, "Its key is gone here")
    // An answer that comes from a place the machine was not asked at is not believed.
    guest.sync.remove(door.id); guest.sent = []
    guest.sync.pairing = true; door.sync.pairing = true
    let lure = offer(of: door, to: guest.address)
    guest.sync.candidatesForTests([door.address]); guest.sync.take(.offer(lure.text), from: door.address)
    guest.sync.resolvedForTests("192.0.2.1", [door.address])
    precondition(guest.sync.connect(door.id))
    guest.sync.take(.message(SyncMessage(device: door.id, name: "door", clock: 1, state: nil, fresh: false, session: false, half: SyncCipher.half().text), key: SyncCipher.invitation(lure.token)),
                    from: addressC)
    precondition(guest.peers.isEmpty && guest.sync.joining.count == 1)
    guest.sync.remove(door.id); precondition(guest.sync.joining.isEmpty && guest.sync.store.left.count == 1)
    guest.sync.pairing = false; door.sync.pairing = false; guest.sent = []; door.sent = []
    // A machine that asks goes on asking with its list closed, then gives up and says so once.
    guest.sync.pairing = true; door.sync.pairing = true
    let again = offer(of: door, to: guest.address)
    guest.sync.candidatesForTests([door.address]); guest.sync.take(.offer(again.text), from: door.address)
    guest.sync.resolvedForTests("192.0.2.1", [door.address])
    precondition(guest.sync.connect(door.id))
    guest.sync.pairing = false; guest.sent = []
    guest.time += Sync.joinLife; guest.sync.update()
    precondition(guest.sent.count == 1 && guest.sent[0].key == SyncCipher.invitation(again.token) && guest.sync.joining.count == 1)
    guest.sent = []; guest.time += 1; guest.sync.update()
    precondition(guest.sent.isEmpty && guest.sync.joining.isEmpty && guest.sync.takeUnanswered() == door.sync.name && guest.sync.takeUnanswered() == nil)
    // Each asked the other: both people asked, so neither is left to accept. Each machine accepts at once, which makes
    // two keys, and both keep the same one whichever way the messages cross.
    func found(_ host: Machine, by seeker: Machine) {
        let handed = offer(of: host, to: seeker.address)
        seeker.sync.candidatesForTests([host.address]); seeker.sync.take(.offer(handed.text), from: host.address)
        for name in handed.hosts { seeker.sync.resolvedForTests(name, [host.address]) }
    }
    func settled(_ x: Machine, _ y: Machine) -> Bool {
        x.peers.count == 1 && y.peers.count == 1 && x.peers[0].key == y.peers[0].key && x.peers[0].id == y.id && y.peers[0].id == x.id
            && [x, y].allSatisfy { $0.sync.joining.isEmpty && $0.sync.asking.isEmpty && $0.sync.settling.isEmpty && $0.sync.store.left.isEmpty && $0.sync.takeUnanswered() == nil }
    }
    door.sync.pairing = false; door.sync.pairing = true; guest.sync.pairing = true; door.sent = []; guest.sent = []
    found(door, by: guest); found(guest, by: door)
    precondition(guest.sync.connect(door.id) && door.sync.connect(guest.id))
    quiet(guest); quiet(door); pass(guest, to: door)
    precondition(door.sync.asking.isEmpty && door.sync.settling.count == 1 && door.sync.joining.count == 1 && door.peers.isEmpty, "Accepted without a click, and still asking")
    precondition(door.delegate.syncSettings.deviceRows().map(\.stage) == [.settling], "One row for the machine")
    for _ in 0..<3 { quiet(door); pass(door, to: guest); quiet(guest); pass(guest, to: door) }
    precondition(settled(door, guest), "Both asks crossed")
    door.sync.pairing = false; guest.sync.pairing = false
    // One's answer comes before the other's ask: that ask is not listed for a click once they are connected.
    door.sync.remove(guest.id); pass(door, to: guest); pass(guest, to: door)
    precondition(door.peers.isEmpty && guest.peers.isEmpty && door.sync.store.left.isEmpty)
    door.sync.pairing = true; guest.sync.pairing = true; door.sent = []; guest.sent = []
    found(door, by: guest); found(guest, by: door)
    precondition(guest.sync.connect(door.id) && door.sync.connect(guest.id))
    quiet(guest); quiet(door)
    let crossing = door.sent; door.sent = []
    pass(guest, to: door); quiet(door); pass(door, to: guest)
    precondition(guest.peers.count == 1 && guest.sync.joining.isEmpty, "Its own ask was accepted there")
    for item in crossing { guest.sync.take(item.packet, from: door.address) }
    precondition(guest.sync.asking.isEmpty && guest.sync.settling.isEmpty, "What that machine asked before it was connected")
    for _ in 0..<3 { quiet(guest); pass(guest, to: door); quiet(door); pass(door, to: guest) }
    precondition(settled(door, guest))
    door.sync.pairing = false; guest.sync.pairing = false; door.sent = []; guest.sent = []
    // Whichever of the two has the greater ID, and whichever ask arrives first.
    for (index, order) in [(0, 1), (1, 0)].enumerated() {
        let pair = [Machine("low", at: "192.0.2.31", sources: [korean, abc], mode: .always, device: "AAAAAAAA-\(index)"),
                    Machine("high", at: "192.0.2.32", sources: [korean, abc], mode: .always, device: "BBBBBBBB-\(index)")]
        let early = pair[order.0], late = pair[order.1]
        early.sync.pairing = true; late.sync.pairing = true
        found(early, by: late); found(late, by: early)
        precondition(early.sync.connect(late.id) && late.sync.connect(early.id))
        quiet(early); quiet(late); pass(early, to: late)
        precondition(late.sync.settling.count == 1 && late.sync.joining.count == 1)
        for _ in 0..<3 { quiet(late); pass(late, to: early); quiet(early); pass(early, to: late) }
        precondition(settled(early, late), "Both asks crossed, the greater ID \(order.0 == 1 ? "first" : "second")")
    }
    // An ask naming a machine asked from here, from somewhere else: the token goes to any machine that looks, so one
    // of them could. It waits for a click like any other.
    door.sync.remove(guest.id); pass(door, to: guest); pass(guest, to: door)
    door.sync.pairing = true; guest.sync.pairing = true; door.sent = []; guest.sent = []
    found(door, by: guest); found(guest, by: door)
    precondition(door.sync.connect(guest.id))
    let feint = SyncMessage(device: guest.id, name: "guest", clock: 1, state: nil, fresh: false, session: false, join: ["192.0.2.66"], half: SyncCipher.half().text)
    door.sync.take(.message(feint, key: SyncCipher.invitation(guest.sync.found[door.id]!.offer.token)), from: SyncLink.resolve("192.0.2.66")[0])
    precondition(door.sync.settling.isEmpty && door.sync.asking[guest.id] != nil && door.sync.joining[guest.id] != nil && door.peers.isEmpty, "Not accepted by itself")
    door.time += Sync.askLife + 1; door.sync.update(); precondition(door.sync.asking.isEmpty)
    // The real one, shortly before this machine's own ask is over: that ask stays until the two have a key.
    door.time += 50; door.sync.update(); door.sent = []
    precondition(guest.sync.connect(door.id))
    quiet(guest); pass(guest, to: door)
    precondition(door.sync.settling.count == 1 && door.sync.joining.count == 1)
    door.time += 4; door.sync.update(); precondition(door.sync.joining.count == 1 && door.sync.takeUnanswered() == nil, "Past the time it was given")
    for _ in 0..<3 { quiet(door); pass(door, to: guest); quiet(guest); pass(guest, to: door) }
    precondition(settled(door, guest))
    door.sync.pairing = false; guest.sync.pairing = false; door.sent = []; guest.sent = []
    // A command for the source this Mac is in already, while it types on a machine that is elsewhere: that one is told,
    // as from the menu. With both there, there is nothing to tell.
    let hand = Machine("hand", at: "192.0.2.41", sources: [korean, abc], mode: .always), far = Machine("far", at: "192.0.2.42", sources: [korean, abc], mode: .always)
    if let present = hand.delegate.currentSource {
        let other = present.id == korean.id ? abc : korean
        hand.delegate.sourceCache = (list: [present, other], layouts: Set([present, other].filter { $0.language == "en" }.map(\.id)))
        connect(far, to: hand); hand.sent = []
        hand.front = true; hand.delegate.syncAnnounce(other); hand.sent = []
        precondition(hand.delegate.syncBase == other)
        let told = hand.delegate.runCommand(["source", present.id])
        precondition(told.exit == CLI.Exit.ok && told.json["switched"] as? Bool == false && hand.sent.last?.message.state?.source == present.id
            && hand.delegate.syncBase == present, "The machine typed on follows")
        hand.sent = []
        precondition(hand.delegate.runCommand(["source", present.id]).exit == CLI.Exit.ok && hand.sent.isEmpty)
        // A source's own key goes on from the source both are in as well: this Mac's own may have stayed in that source.
        hand.defaults.set(true, forKey: "addedSources"); hand.defaults.set(false, forKey: "preserveCapsLock")
        hand.delegate.syncAnnounce(other); hand.sent = []
        if let key = CGEvent(keyboardEventSource: nil, virtualKey: 80, keyDown: true), hand.delegate.currentSource?.id == present.id {
            precondition(hand.delegate.switchToKeySource(present.id, key: key) && hand.sent.last?.message.state?.source == present.id
                && hand.delegate.syncBase == present, "Told, though this Mac is there already")
            hand.sent = []
            precondition(hand.delegate.switchToKeySource(present.id, key: key) && hand.sent.isEmpty, "Both there")
        }
    }

    // With the device list open on both, a machine finds the other on the tailnet.
    let seeker = Machine("seeker", at: "100.64.0.1", sources: [korean, abc], mode: .always), shown = Machine("shown", at: "100.64.0.2", sources: [korean, abc], mode: .always)
    seeker.sync.candidatesForTests([shown.address]); seeker.sync.update()
    precondition(seeker.sent.isEmpty, "Nothing goes to a machine that is not connected while the list is closed")
    seeker.sync.pairing = true; seeker.sync.update()
    precondition(seeker.sent.count == 1 && seeker.sent[0].packet == .probe && seeker.sent[0].to == [shown.address])
    seeker.sync.update(); precondition(seeker.sent.count == 1, "Asked every few seconds")
    pass(seeker, to: shown); precondition(shown.sent.isEmpty, "Its list is closed")
    shown.sync.pairing = true
    shown.sync.take(.probe, from: addressC); precondition(shown.sent.isEmpty, "Asked from outside the tailnet")
    shown.sync.take(.probe, from: seeker.address); precondition(shown.sent.isEmpty, "Asked from an address of the tailnet's range that Tailscale does not list")
    shown.sync.candidatesForTests([seeker.address])
    seeker.time += 4; seeker.sync.update(); pass(seeker, to: shown)
    guard shown.sent.count == 1, case .offer(let offered) = shown.sent[0].packet, let handed = SyncOffer(text: offered) else { preconditionFailure("Answered with an offer") }
    precondition(shown.sent[0].to == [seeker.address] && handed.id == shown.id && handed.hosts == ["100.64.0.2"])
    seeker.sync.take(.offer(offered), from: addressC); precondition(seeker.sync.found.isEmpty, "An answer from a machine that was not asked")
    pass(shown, to: seeker)
    precondition(Array(seeker.sync.found.keys) == [shown.id] && seeker.sync.found[shown.id]?.address == shown.address)
    seeker.sync.resolvedForTests("100.64.0.2", [shown.address])
    precondition(!seeker.sync.connect("unknown") && seeker.sync.connect(shown.id)); quiet(seeker)
    pass(seeker, to: shown)
    precondition(shown.peers.isEmpty && Array(shown.sync.asking.keys) == [seeker.id] && seeker.peers.isEmpty)
    precondition(shown.sync.accept(seeker.id)); quiet(shown); pass(shown, to: seeker); quiet(seeker); pass(seeker, to: shown)
    quiet(shown); pass(shown, to: seeker); quiet(seeker); pass(seeker, to: shown)
    precondition(seeker.peers.map(\.id) == [shown.id] && shown.peers.map(\.id) == [seeker.id] && seeker.peers[0].key == shown.peers[0].key && seeker.sync.joining.isEmpty)
    // A machine found is listed while it keeps answering.
    seeker.time += Sync.foundLife + 1; seeker.sync.update(); precondition(seeker.sync.found.isEmpty)
    shown.sync.pairing = false; shown.sent = []
    shown.sync.take(.message(SyncMessage(device: "stranger", name: "stranger", clock: 1, state: nil, fresh: false, session: false, join: ["100.64.0.9"], half: SyncCipher.half().text),
                             key: SyncCipher.invitation(handed.token)), from: SyncLink.resolve("100.64.0.9")[0])
    precondition(shown.sent.isEmpty && shown.peers.count == 1 && shown.sync.asking.isEmpty)
    // Sync turned off and on again: the machine that heard this one all along answers at once, so each hears the other.
    seeker.sync.pairing = false; seeker.sent = []
    precondition(seeker.sync.devices[shown.id] != nil && shown.sync.devices[seeker.id] != nil)
    seeker.defaults.set(SyncMode.off.rawValue, forKey: "sync"); seeker.sync.update()
    precondition(seeker.sync.devices.isEmpty && seeker.sent.isEmpty)
    seeker.defaults.set(SyncMode.always.rawValue, forKey: "sync")
    seeker.sync.resolvedForTests("100.64.0.2", [shown.address]); seeker.sync.update()
    precondition(seeker.sent.count == 1 && seeker.sent[0].to == [shown.address] && seeker.sent[0].message.greet == true && !seeker.sent[0].message.fresh)
    // Lost on the way, the greeting is said again soon.
    seeker.sent = []; seeker.time += 1; seeker.wall += 1000; seeker.sync.update(); precondition(seeker.sent.isEmpty)
    seeker.time += 1.5; seeker.wall += 1500; seeker.sync.update()
    precondition(seeker.sent.count == 1 && seeker.sent[0].message.greet == true)
    pass(seeker, to: shown)
    precondition(shown.sent.count == 1 && shown.sent[0].to == [seeker.address] && shown.sent[0].message.greet == nil, "Answered, though this one was heard all along")
    pass(shown, to: seeker)
    precondition(seeker.sync.devices[shown.id] != nil && seeker.sent.count == 1 && seeker.sent[0].message.greet == nil)
    pass(seeker, to: shown); precondition(shown.sent.isEmpty, "And no more")
    seeker.time += 5; seeker.wall += 5000; seeker.sync.update(); precondition(seeker.sent.isEmpty, "Heard, it is written to now and then as before")
    // A machine that stays silent is not written to often for long.
    seeker.defaults.set(SyncMode.off.rawValue, forKey: "sync"); seeker.sync.update()
    seeker.defaults.set(SyncMode.always.rawValue, forKey: "sync")
    seeker.sync.resolvedForTests("100.64.0.2", [shown.address]); seeker.sync.update(); seeker.sent = []
    seeker.time += Sync.eagerLife + 1; seeker.wall += 11_000; seeker.sync.update(); precondition(seeker.sent.isEmpty)
    seeker.time += 10; seeker.wall += 10_000; seeker.sync.update()
    precondition(seeker.sent.count == 1 && seeker.sent[0].message.greet == true)
    pass(seeker, to: shown); pass(shown, to: seeker); seeker.sent = []
    // The source a machine is in when it starts, or when sync comes on, is not a switch: nobody is pulled to it.
    let calm = Machine("calm", at: "192.0.2.21", sources: [korean, abc], mode: .always), keen = Machine("keen", at: "192.0.2.22", sources: [korean, abc], mode: .always)
    calm.sync.observe(calm.source); precondition(calm.sync.ledger.newest == nil && calm.sent.isEmpty)
    connect(calm, to: keen)
    calm.defaults.set(SyncMode.off.rawValue, forKey: "sync"); calm.sync.update(); calm.source = abc
    precondition(calm.sync.shared == nil)
    calm.defaults.set(SyncMode.always.rawValue, forKey: "sync"); calm.sync.observe(abc)
    calm.sync.resolvedForTests("192.0.2.22", [keen.address]); calm.sync.update(); calm.wall += 30_000; calm.sync.update()
    precondition(calm.sync.ledger.newest == nil && !calm.sent.contains { $0.message.fresh || $0.message.state != nil }, "Where it is, said to nobody")
    pass(calm, to: keen); pass(keen, to: calm); calm.sent = []; keen.sent = []
    precondition(keen.source == korean && keen.selected.isEmpty)
    calm.change(korean); precondition(calm.sent.count == 1 && calm.sent[0].message.fresh && calm.sent[0].message.state?.source == korean.id, "The first switch after is news")
    pass(calm, to: keen); precondition(keen.sent.isEmpty && keen.selected.isEmpty, "Already there")
    // A second switch heard before the first landed: the source passed on the way is not news, or the machine that
    // switched twice would be sent back to it.
    keen.sync.select = { [unowned keen] target, _ in keen.selected.append(target.id); keen.source = target }
    calm.change(abc); pass(calm, to: keen); calm.change(korean); pass(calm, to: keen)
    precondition(keen.selected == [abc.id, korean.id] && keen.sync.shared == korean.id)
    keen.sync.observe(abc); precondition(keen.sent.isEmpty, "Passed on the way")
    keen.sync.observe(korean); precondition(keen.sent.isEmpty, "Where the group is")
    keen.sync.select = { [unowned keen] target, _ in keen.selected.append(target.id); keen.source = target; keen.sync.observe(target) }
    keen.change(abc); precondition(keen.sent.count == 1 && keen.sent[0].message.fresh, "Its own switch right after is news")
    pass(keen, to: calm); precondition(calm.source == abc && calm.sent.isEmpty); keen.sent = []
    // The lock screen selects a source of its own and gives the old one back: neither is a switch.
    keen.engine.sessionAway = { true }; keen.sync.update(); keen.change(korean); precondition(keen.sent.isEmpty)
    keen.engine.sessionAway = { false }; keen.change(abc); precondition(keen.sent.isEmpty, "Given back as the lock screen is left")
    keen.sync.update(); keen.time += 1; keen.sync.update()
    keen.change(korean); precondition(keen.sent.count == 1 && keen.sent[0].message.fresh, "Back, a switch is news again")
    pass(keen, to: calm); precondition(calm.source == korean); keen.sent = []; calm.sent = []
    // A switch missed on the lock screen applies once the machine is back, after the lock screen gave its source back.
    keen.engine.sessionAway = { true }; keen.sync.update(); calm.change(abc); pass(calm, to: keen)
    precondition(keen.source == korean && keen.sent.isEmpty)
    keen.engine.sessionAway = { false }; keen.sync.update(); precondition(keen.source == korean, "Not yet")
    keen.time += 1; keen.sync.update()
    precondition(keen.source == abc && keen.sync.shared == abc.id && keen.sent.isEmpty, "Caught up")
    // Not when a switch was made here since.
    keen.engine.paused = true; calm.change(korean); pass(calm, to: keen); keen.engine.paused = false
    keen.wall += 60_000; keen.change(korean); keen.change(abc); keen.sent = []; keen.sync.update()
    precondition(keen.source == abc && keen.sent.allSatisfy { !$0.message.fresh }, "The newer one is its own")
    pass(keen, to: calm); precondition(calm.source == abc, "Said with its next greeting"); calm.sent = []; keen.sent = []
    // The device list stays open while sync goes off and on, and looks again.
    keen.sync.pairing = true; keen.sync.candidatesForTests([calm.address]); keen.sync.update(); keen.sent = []
    keen.defaults.set(SyncMode.off.rawValue, forKey: "sync"); keen.sync.update()
    keen.defaults.set(SyncMode.always.rawValue, forKey: "sync"); keen.sync.update()
    precondition(keen.sync.pairing && keen.sent.contains { $0.packet == .probe }, "Still looking")
    keen.sync.pairing = false; keen.sent = []
    // A command looks for a while, which each further one starts again. The device list looks for as long as it is open.
    keen.sync.look(); precondition(keen.sync.pairing && keen.sync.searching)
    keen.time += 100; keen.sync.look(); keen.time += 100; keen.sync.update(); precondition(keen.sync.pairing && !keen.sync.searching, "Started again by the second")
    keen.time += 30; keen.sync.update(); precondition(!keen.sync.pairing)
    keen.sync.listOpen = true
    keen.time += 500; keen.sync.look(); keen.time += 500; keen.sync.update(); precondition(keen.sync.pairing, "The list is open")
    keen.sync.listOpen = false; precondition(!keen.sync.pairing, "Closed after the command's time was over")
    // Closed before it is over, the command's time goes on.
    keen.sync.look(); keen.sync.listOpen = true; keen.time += 60; keen.sync.listOpen = false; keen.sync.update()
    precondition(keen.sync.pairing)
    keen.time += 70; keen.sync.update(); precondition(!keen.sync.pairing)
    keen.sent = []
    // A machine found is asked where it answered from. Where its offer says it is could be anyone's address.
    let bait = Machine("bait", at: "192.0.2.23", sources: [korean, abc], mode: .always)
    bait.sync.pairing = true; calm.sync.pairing = true
    let said = offer(of: bait, to: calm.address)
    calm.sync.candidatesForTests([bait.address])
    calm.sync.take(.offer(SyncOffer(id: said.id, name: said.name, hosts: ["192.0.2.99"], token: said.token).text), from: bait.address)
    precondition(calm.sync.connect(bait.id) && calm.sync.joining[bait.id]?.hosts == ["192.0.2.23"])
    calm.sync.remove(bait.id); calm.sync.pairing = false; bait.sync.pairing = false; calm.sent = []
    // A clock at its end does not stop a machine.
    var worn = SyncLedger(device: "worn", nowMs: .max)
    precondition(worn.publish(source: abc.id, language: "en", nowMs: 1).clock == .max)
    // The Macs of the tailnet that are on, as Tailscale lists them.
    let status = Data(#"{"Self":{"OS":"macOS","Online":true,"TailscaleIPs":["100.64.0.1"]},"Peer":{"a":{"OS":"macOS","Online":true,"TailscaleIPs":["100.64.0.3","fd7a:115c:a1e0::3"]},"b":{"OS":"macOS","Online":false,"TailscaleIPs":["100.64.0.4"]},"c":{"OS":"linux","Online":true,"TailscaleIPs":["100.64.0.5"]},"d":{"OS":"macOS","Online":true,"TailscaleIPs":["100.64.0.2"]}}}"#.utf8)
    precondition(Tailnet.macs(in: status) == ["100.64.0.2", "100.64.0.3"] && Tailnet.macs(in: Data("{}".utf8)).isEmpty && Tailnet.macs(in: Data()).isEmpty)
    precondition(Tailnet.holds(SyncLink.resolve("100.64.0.1")[0]) && Tailnet.holds(SyncLink.resolve("100.127.255.254:4000")[0]) && Tailnet.holds(SyncLink.resolve("fd7a:115c:a1e0::3")[0])
        && !Tailnet.holds(SyncLink.resolve("100.128.0.1")[0]) && !Tailnet.holds(SyncLink.resolve("192.0.2.1")[0]) && !Tailnet.holds(SyncLink.resolve("2001:db8::7")[0]))
    // An offer as it goes over the port: whole, or not taken.
    let written = SyncOffer(id: "id", name: "noye의 Mac", hosts: ["mac.local", "192.0.2.7"], token: "abcde-fghjk")
    precondition(written.text.hasPrefix("gksdud-sync:") && !written.text.contains("=") && SyncOffer(text: "  " + written.text + "\n") == written)
    precondition(SyncOffer(text: "") == nil && SyncOffer(text: "abcde-fghjk") == nil && SyncOffer(text: String(written.text.dropLast(9))) == nil
        && SyncOffer(text: SyncOffer(id: "id", name: "Mac", hosts: [], token: "token").text) == nil && SyncOffer(text: SyncOffer(id: "id", name: "Mac", hosts: ["a"], token: "").text) == nil)
    print("PASS: sync messages sealed by key, newest switch wins in any order, ties, catching up, remote sessions only, held entry switch, address parsing, asking a machine found on the tailnet while both lists are open, a key made of two halves once a person accepts, connected when both have it, removal dropping the key on both, echo suppression, unmatched languages, lock and pause, a switch told by its machine alone, each asking the other, controlling base and toggle, heard again after off and on")
}
#endif
