import AppKit
import Carbon
import CryptoKit
import SystemConfiguration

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
