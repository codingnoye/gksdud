import AppKit
import Carbon

#if TESTS
// Preserve an actionable failure location in optimized CI builds, where Swift's
// precondition trap otherwise loses its message and buffered stdout.
func featureCheck(_ condition: @autoclosure () -> Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard condition() else {
        fputs("FAIL: \(file):\(line) \(message)\n", stderr)
        exit(1)
    }
}

func runFeatureTests() {
    featureCheck(ReleaseVersion("v1.10.0")! > ReleaseVersion("1.9.9")!)
    featureCheck(ReleaseVersion("1.2")! == ReleaseVersion("1.2.0")!)
    featureCheck(ReleaseVersion("2.0.1")! < ReleaseVersion("2.0.1.0.1")! && ReleaseVersion("2.0.1.0.9")! < ReleaseVersion("2.0.1.1")!
        && ReleaseVersion("2.0.1.1")! < ReleaseVersion("2.0.1.1.1")! && ReleaseVersion("2.0.1.1.30")! < ReleaseVersion("2.0.2")!)
    featureCheck(["2.0.1", "2.0.1.1", "2.0.1.1.3", "2.0.1.0.3"].map { ReleaseVersion($0)!.channel } == [.stable, .prerelease, .canary, .canary])
    for invalid in ["pre-v1.3.0", "1.3.0-beta", "1..2", "1.2x", "", "1.2.99999999999999999999999", "1.2.3.4.5.6"] { featureCheck(ReleaseVersion(invalid) == nil) }
    func release(_ body: String?, tag: String = "v1.3.0", url: String = "https://github.com/codingnoye/gksdud/releases/tag/v1.3.0", draft: Bool = false, pre: Bool = false) -> AppRelease {
        AppRelease(tag_name: tag, html_url: url, body: body, draft: draft, prerelease: pre)
    }
    let sample = release("### 요약\r\n\r\n- 탭 추가\r\n- 특수문자 개선\r\n\r\n### 설치\r\n이 내용은 표시하지 않습니다.")
    featureCheck(sample.summary.contains("탭 추가") && !sample.summary.contains("설치"))
    featureCheck(release("## 요약\n<!-- 게시 전 요약 작성 -->\n## 설치").summary == release(nil).summary)
    featureCheck(release("## 요약\n본문\n### 세부\n세부 내용\n## 설치\n비표시").summary == "본문\n### 세부\n세부 내용")
    featureCheck(release("**요약**\n본문\n## 설치\n비표시").summary == "본문")
    featureCheck(release("## 설치\n설치 안내").summary == release(nil).summary)
    featureCheck(release("```\n## 요약\n잘못된 요약\n```\n## 요약\n정상\n## 설치").summary == "정상")
    let warned = release("### 요약\n- 탭 추가\n\n### 경고\n- 접근성 권한을 다시 허용해주세요.\n  - 시스템 설정\n\n### 설치\n비표시")
    featureCheck(warned.summary == "- 탭 추가" && warned.warning == "- 접근성 권한을 다시 허용해주세요.\n  - 시스템 설정", warned.warning)
    featureCheck(warned.warningItems == ["* 접근성 권한을 다시 허용해주세요.", "  * 시스템 설정"] && sample.warning.isEmpty && release(nil).warningItems.isEmpty)
    let linked = AppRelease.links("* [안내](https://github.com/codingnoye/gksdud/wiki) 참고, https://example.com/a.b. 주소 http://x.kr에서 [로컬](file:///etc) gksdud-1.0.zip")
    featureCheck(linked.text == "* 안내 참고, https://example.com/a.b. 주소 http://x.kr에서 [로컬](file:///etc) gksdud-1.0.zip", linked.text)
    featureCheck(linked.links.map { $0.url.absoluteString } == ["https://github.com/codingnoye/gksdud/wiki", "https://example.com/a.b", "http://x.kr"], "\(linked.links)")
    featureCheck(linked.links.map { (linked.text as NSString).substring(with: $0.range) } == ["안내", "https://example.com/a.b", "http://x.kr"])
    featureCheck(AppRelease.links("[https://a.com](https://a.com) https://").links.map { $0.range } == [NSRange(location: 0, length: 13)])
    featureCheck(AppRelease.links("**https://a.com**").links.map { $0.url.absoluteString } == ["https://a.com"], "Bold marks are not part of the address")
    featureCheck(release("**[경고]**\n권한\n## 설치").warning == "권한" && release("## [경고]\n권한").warning == "권한")
    featureCheck(sample.isNewer(than: "1.2.0") && !sample.isNewer(than: "1.3.0") && !sample.isNewer(than: "2.0.0"))
    featureCheck(!release(nil, draft: true).isNewer(than: "1.2.0"))
    featureCheck(!release(nil, pre: true).isNewer(than: "1.2.0"))
    featureCheck(!release(nil, url: "https://github.com.evil.test/codingnoye/gksdud/releases/tag/v3.0").isNewer(than: "1.2.0"))
    let suite = "io.gksdud.feature-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var now = Date(timeIntervalSince1970: 100_000), requests = 0
    var completion: ((Data?, URLResponse?, Error?) -> Void)?
    let checker = UpdateChecker(defaults: defaults, installedVersion: "1.2.0", channel: .stable, now: { now }, fetch: { request, done in
        requests += 1; completion = done
        featureCheck(request.url?.host == "api.github.com" && request.timeoutInterval == 20)
    })
    func respond(_ status: Int, _ data: Data?) {
        completion?(data, HTTPURLResponse(url: URL(string: "https://api.github.com")!, statusCode: status, httpVersion: nil, headerFields: nil), nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    checker.check(); checker.check(force: true); featureCheck(requests == 1, "Coalesce concurrent requests")
    respond(200, try! JSONEncoder().encode([sample])); featureCheck(checker.available != nil && !checker.checking)
    checker.check(); featureCheck(requests == 1)
    now += 86401; checker.check(); featureCheck(requests == 2)
    respond(503, nil); featureCheck(checker.available != nil && checker.error != nil, "Offline checks preserve cached notification")
    let relaunched = UpdateChecker(defaults: defaults, installedVersion: "1.2.0", channel: .stable)
    featureCheck(relaunched.available != nil)
    let upgraded = UpdateChecker(defaults: defaults, installedVersion: "1.3.0", channel: .stable)
    featureCheck(upgraded.available == nil)
    checker.check(force: true); respond(200, Data("{}".utf8)); featureCheck(checker.error != nil && checker.available != nil)
    checker.check(force: true); respond(200, try! JSONEncoder().encode([release(nil, tag: "v1.2.0")]))
    featureCheck(checker.available == nil && checker.error == nil)
    func stable(_ version: String, _ body: String?) -> AppRelease { release(body, tag: "v\(version)", url: "https://github.com/codingnoye/gksdud/releases/tag/v\(version)") }
    checker.check(force: true)
    respond(200, try! JSONEncoder().encode([stable("1.2.5", "### 요약\n\n* 수정\n\n### 경고\n권한을 다시 허용\n\n### 설치\n비표시"), release(nil, tag: "pre-v1.4.0", pre: true),
                                            release(nil, tag: "canary-v1.4.0", pre: true), stable("1.3.0", "### 요약\n- 탭 추가\n  - 세부\n+ 개선\n문장"),
                                            stable("1.2.8", "### 요약\n- 작은 수정\n### 경고\n- 설정 초기화"), stable("1.2.0", "### 요약\n- 설치된 버전\n### 경고\n- 표시 안 함"), stable("1.1.0", nil)]))
    featureCheck(checker.pending.map(\.tag_name) == ["v1.3.0", "v1.2.8", "v1.2.5"] && checker.available?.tag_name == "v1.3.0", "Newer stable releases, newest first")
    func shown(_ text: String) -> String { AppRelease.links(text).text }
    featureCheck(shown(checker.summary) == "v1.3.0\n* 탭 추가\n  * 세부\n* 개선\n* 문장\n\nv1.2.8\n* 작은 수정\n\nv1.2.5\n* 수정", checker.summary)
    featureCheck(AppRelease.links(checker.summary).links.map { $0.url.absoluteString } == ["1.3.0", "1.2.8", "1.2.5"].map { "https://github.com/codingnoye/gksdud/releases/tag/v\($0)" },
                 "Each version links to its release page")
    featureCheck(shown(checker.warnings) == "v1.2.8\n* 설정 초기화\n\nv1.2.5\n* 권한을 다시 허용", "Warnings of every version the update installs: \(checker.warnings)")
    let partly = UpdateChecker(defaults: defaults, installedVersion: "1.2.5", channel: .stable)
    featureCheck(shown(partly.summary) == "v1.3.0\n* 탭 추가\n  * 세부\n* 개선\n* 문장\n\nv1.2.8\n* 작은 수정" && shown(partly.warnings) == "v1.2.8\n* 설정 초기화")
    featureCheck(UpdateChecker(defaults: defaults, installedVersion: "1.2.8", channel: .stable).warnings.isEmpty)
    featureCheck(stable("1.3.0", nil).summaryItems == ["* " + release(nil).summary])
    var both = stable("1.3.0", nil)
    both.assets = ["gksdud-1.3.0-macos-universal.zip", "gksdud-1.3.0.zip", "SHA256SUMS"].map { ReleaseAsset(name: $0, browser_download_url: "", size: 1) }
    featureCheck(both.archiveName == "gksdud-1.3.0.zip", "The Apple-signed archive when there is one")
    both.assets?.removeAll { $0.name == "gksdud-1.3.0.zip" }
    featureCheck(both.archiveName == "gksdud-1.3.0-macos-universal.zip" && stable("1.3.0", nil).archiveName == both.archiveName)
    var signed = stable("1.3.0", nil)
    signed.assets = [ReleaseAsset(name: "gksdud-1.3.0.zip", browser_download_url: "", size: 1)]
    featureCheck(signed.updates("1.3.0", developerID: false) && !signed.updates("1.3.0", developerID: true) && !both.updates("1.3.0", developerID: false)
                 && signed.updates("1.2.0", developerID: true) && !signed.updates("1.3.1", developerID: false), "A self-signed app takes its own version signed by Apple")
    let selfSigned = UpdateChecker(defaults: defaults, installedVersion: "1.3.0", channel: .stable, build: .stable, developerID: false, fetch: { _, done in completion = done })
    selfSigned.check(force: true); respond(200, try! JSONEncoder().encode([stable("1.2.0", nil), signed]))
    featureCheck(selfSigned.available?.tag_name == "v1.3.0" && selfSigned.available?.archiveName == "gksdud-1.3.0.zip" && selfSigned.pending.count == 1)
    featureCheck(UpdateChecker(defaults: defaults, installedVersion: "1.3.0", channel: .stable, developerID: true).available == nil, "Already signed by Apple, nothing to take")
    let v130 = ReleaseVersion("1.3.0")!, v131 = ReleaseVersion("1.3.1")!
    featureCheck(UpdateValidation.accepts(v131, over: v130, movingToDeveloperID: false) && !UpdateValidation.accepts(v130, over: v130, movingToDeveloperID: false)
                 && UpdateValidation.accepts(v130, over: v130, movingToDeveloperID: true) && !UpdateValidation.accepts(v130, over: v131, movingToDeveloperID: true),
                 "The installer takes the same version only on the move to Developer ID")
    print("PASS: numeric versions, release summary boundaries, trusted release URLs, daily schedule, retry/cache/offline/upgrade behavior, summaries and warnings of every newer version, links in them, the Apple-signed archive first, the same version signed by Apple for a self-signed app")
    do { try runUpdateInstallTests() } catch { preconditionFailure("Installer tests: \(error)") }
    do { try runInstanceLockTests() } catch { preconditionFailure("Instance lock tests: \(error)") }
    runPrereleaseTests()
    runOptionInputTests()
    runOptionRepeatTests()
    runNativeOptionSymbolTests()
    runEnglishSwitchTests()
}

func runEnglishSwitchTests() {
    func escape(_ type: CGEventType, _ language: String, _ flags: CGEventFlags = [], repeated: Bool = false, code: Int = kVK_Escape,
                upper: Bool = false, switchingFrom: String? = nil) -> Bool {
        plainEscape(type: type, code: Int64(code), flags: flags, repeated: repeated)
            && escapeNeedsEnglish(language: language, upper: flags.contains(.maskAlphaShift) || upper, switching: language == switchingFrom)
    }
    featureCheck(escape(.keyDown, "ko"), "ESC in Korean ends in English lowercase")
    featureCheck(escape(.keyDown, "en", .maskAlphaShift), "ESC in English uppercase turns Caps Lock off")
    featureCheck(!escape(.keyDown, "en"), "ESC in English lowercase changes nothing")
    featureCheck(escape(.keyDown, "en", upper: true), "ESC before the remembered uppercase is restored still ends lowercase")
    featureCheck(escape(.keyDown, "en", switchingFrom: "en") && !escape(.keyDown, "en", switchingFrom: "ko"),
        "ESC right after a switch away from English comes back")
    featureCheck(!escape(.keyDown, "ja") && !escape(.keyDown, "ja", .maskAlphaShift) && !escape(.keyDown, "")
        && !escape(.keyDown, "ja", upper: true, switchingFrom: "ja"), "Other input sources stay; the switch key would only return to the previous one")
    featureCheck(!escape(.keyDown, "ko", repeated: true), "Held ESC switches once")
    let sent = SentSwitch(from: "ko", at: 10)
    featureCheck(sent.inFlight(now: 10.1, language: "ko"), "A Korean/English key just before ESC is still on its way")
    featureCheck(!sent.inFlight(now: 10.1, language: "en"), "Once the source changed, ESC needs no pulse of its own")
    featureCheck(!sent.inFlight(now: 10.5, language: "ko"), "A pulse macOS ignored does not block later switches")
    featureCheck(englishRoute(from: "en", switching: false) == .now && englishRoute(from: "ko", switching: false) == .sendSwitch,
        "English completes at once; Korean sends a switch")
    featureCheck(englishRoute(from: "ko", switching: true) == .awaitSwitch, "A switch on its way from Korean reaches English by itself")
    featureCheck(englishRoute(from: "en", switching: true) == .sendSwitch, "A switch on its way from English needs another to come back")
    featureCheck(!escape(.keyUp, "ko"))
    featureCheck(!escape(.flagsChanged, "ko", .maskAlphaShift, code: kVK_CapsLock) && !escape(.keyDown, "ko", code: kVK_ANSI_A))
    for modifier: CGEventFlags in [.maskCommand, .maskControl, .maskAlternate, .maskShift] {
        featureCheck(!escape(.keyDown, "ko", modifier), "Modified ESC stays a shortcut")
    }
    do {
        let grave = Int64(kVK_ANSI_Grave), option = CGEventFlags([.maskAlternate]).union(BackquoteSwap.rightOption)
        var swap = BackquoteSwap()
        func press(_ flags: CGEventFlags, korean: Bool = true, code: Int64 = grave, down: Bool = true, repeated: Bool = false) -> CGEventFlags {
            var result = flags; swap.handle(code: code, down: down, repeated: repeated, flags: &result) { korean }; return result
        }
        featureCheck(press([]) == option && press([], down: false) == option && !swap.swapping, "₩ alone types ` in Korean")
        featureCheck(press(option) == [] && press(option, down: false) == [], "Option+₩ types ₩ in Korean")
        featureCheck(press([.maskAlternate, BackquoteSwap.anyOption]) == [] && press([.maskAlternate, CGEventFlags(rawValue: 0x20)]) == [],
            "Either Option key's device bit goes too")
        featureCheck(press(.maskAlphaShift) == option.union(.maskAlphaShift), "Caps Lock stays")
        for kept: CGEventFlags in [.maskShift, .maskCommand, .maskControl, .maskSecondaryFn, [.maskShift, .maskAlternate]] {
            featureCheck(press(kept) == kept && press(kept, down: false) == kept, "Shift and shortcuts stay")
        }
        featureCheck(press([], korean: false) == [] && press([], korean: false, down: false) == [], "Other input sources stay")
        featureCheck(press([], code: Int64(kVK_ANSI_A)) == [] && press([], code: 10) == [], "Only the ₩ key")
        _ = press([])
        featureCheck(press([], korean: false, repeated: true) == option && press([], korean: false, down: false) == option,
            "Repeats and the release follow their press")
        _ = press([], korean: false)
        featureCheck(press([], repeated: true) == [] && press([], down: false) == [], "Even when the source became Korean meanwhile")
        featureCheck(press([], down: false) == [], "A release without its press stays")
        _ = press([]); swap.reset()
        featureCheck(press([], down: false) == [], "A stopped tap forgets the press")
        featureCheck(BackquoteSwap.swaps(InputSourceIdentity(id: "com.apple.inputmethod.Korean.2SetKorean", language: "ko"))
            && BackquoteSwap.swaps(InputSourceIdentity(id: "com.apple.inputmethod.Korean.390Sebulshik", language: "ko"))
            && BackquoteSwap.swaps(InputSourceIdentity(id: "com.apple.inputmethod.Korean.HNCRomaja", language: "ko"))
            && !BackquoteSwap.swaps(InputSourceIdentity(id: "com.apple.inputmethod.Korean.3SetKorean", language: "ko"))
            && !BackquoteSwap.swaps(InputSourceIdentity(id: "org.youknowone.inputmethod.Gureum.han2", language: "ko"))
            && !BackquoteSwap.swaps(InputSourceIdentity(id: "com.apple.keylayout.ABC", language: "en")) && !BackquoteSwap.swaps(nil),
            "Apple Korean input modes with ₩ on that key only")
    }
    for initial in [false, true] {
        for korean in [false, true] {
            var caps = EnglishCapsState()
            caps.enable(actual: initial)
            caps.willSwitch(english: true, actual: initial, longPress: false); caps.switching = false
            caps.capsKeyChanged(english: false, actual: !initial, korean: korean)
            caps.willSwitch(english: false, actual: !initial, longPress: false)
            featureCheck(caps.target(english: true) == (korean ? !initial : initial),
                "Caps Lock pressed in Korean sets the English case only with Caps Lock in Korean on")
        }
    }
    var caps = EnglishCapsState()
    caps.enable(actual: false)
    caps.willSwitch(english: true, actual: false, longPress: false)
    caps.capsKeyChanged(english: false, actual: true, korean: true)
    featureCheck(caps.target(english: true) == false, "A Caps Lock change during a switch is still ignored")
    var into = EnglishCapsState()
    into.enable(actual: false)
    into.willSwitch(english: false, actual: false, longPress: false)
    into.capsKeyChanged(english: true, actual: true)
    featureCheck(into.target(english: true) == true, "A Caps Lock press on the way into English is the user's; only Korean turns the lock off")
    into.switching = false
    into.willSwitch(english: true, actual: true, longPress: false)
    into.capsKeyChanged(english: true, actual: false)
    featureCheck(into.target(english: true) == true, "A reset on the way into Korean is still ignored")
    into.switching = false; into.switching = true
    into.capsKeyChanged(english: true, actual: false)
    featureCheck(into.target(english: true) == true, "A switch it did not see start is not taken for one into English")

    let suite = "io.gksdud.english-switch-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let keyboard = TestKeyboard("english-switch-1", name: "Keyboard", serial: "english-switch")
    let engine = Engine(defaults: defaults, discover: { [keyboard] })
    _ = engine.keyboards.reconcile(sources: engine.defaultSources, target: f19, active: true)
    featureCheck(!engine.koreanCapsLock && !engine.escapeToEnglish && !engine.swapBackquote, "These keys are opt-in")
    featureCheck(!engine.capsLockSwitches())
    engine.defaultSources = [sources[0], sources[2]]
    featureCheck(engine.capsLockSwitches(), "Caps Lock among default Korean/English keys")
    featureCheck(!engine.capsLockSwitches([sources[0]]) && engine.capsLockSwitches([sources[3], sources[2]]), "Checks keys before saving them")
    engine.keyboards.setSources([sources[2]], for: keyboard.identity.key)
    engine.defaultSources = [sources[0]]
    featureCheck(engine.capsLockSwitches(), "Caps Lock as one keyboard's own key")
    engine.keyboards.setMode(.off, for: keyboard.identity.key)
    featureCheck(!engine.capsLockSwitches(), "Keyboards left off do not count")
    engine.defaultSources = [sources[2]]
    featureCheck(engine.capsLockSwitches(), "New keyboards follow the default")
    engine.keyboards.defaultEnabled = false
    featureCheck(!engine.capsLockSwitches())
    engine.keyboards.setMode(.on, for: keyboard.identity.key); engine.keyboards.setSources(nil, for: keyboard.identity.key)
    featureCheck(engine.capsLockSwitches(), "An enabled keyboard following the default")
    defaults.set(true, forKey: "koreanCapsLock")
    featureCheck(!engine.koreanCapsLock, "Caps Lock in Korean waits while Caps Lock is a Korean/English key, however it was saved")
    engine.keyboards.setMode(.off, for: keyboard.identity.key)
    featureCheck(engine.koreanCapsLock, "and comes back once it is not")
    print("PASS: ESC to English lowercase from Korean only, modifier and repeat exclusions, a remembered uppercase, a switch already on its way from either source, Caps Lock in Korean setting the English case, Caps Lock key conflicts")
}

func runOptionInputTests() {
    let korean = InputSourceIdentity(id: "ko", language: "ko"), english = InputSourceIdentity(id: "en", language: "en")
    var current = korean, front: pid_t? = 42, clock = 0.0
    var events: [CGEvent] = [], transitions: [String] = [], jobs: [(Double, () -> Void)] = []
    var selectWorks = true, selectedChanges = true, englishAvailable = true, canReturn = true
    var warnings: [String] = []
    let marker: Int64 = 191919
    let controller = OptionInputController(environment: .init(current: { current }, english: { englishAvailable ? english : nil }, select: {
        transitions.append($0.id)
        if $0 == korean && !canReturn { return false }
        if selectWorks && selectedChanges { current = $0 }
        return selectWorks
    }, frontmost: { front }, post: { events.append($0) }, later: { delay, action in jobs.append((clock + delay, action)) }, clock: { clock }, deadState: { _, event, state in
        if state != 0 { return 0 }
        return [14, 32, 34, 45, 50].contains(event.getIntegerValueField(.keyboardEventKeycode))
            && event.flags.contains(.maskAlternate) && !event.flags.contains(.maskShift) ? 1 : 0
    }), marker: marker)
    controller.report = { warnings.append($0) }
    func event(_ key: Int64, _ flags: CGEventFlags = [], _ down: Bool = true) -> CGEvent {
        let value = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down)!
        value.flags = flags; return value
    }
    func drain() {
        var count = 0
        while !jobs.isEmpty {
            jobs.sort { $0.0 < $1.0 }; let job = jobs.removeFirst(); clock = job.0; job.1()
            count += 1; featureCheck(count < 1000, "Transactions must terminate")
        }
    }
    let option: CGEventFlags = [.maskAlternate], both: CGEventFlags = [.maskAlternate, .maskShift]
    for flags in [option, both] {
        for key: Int64 in [0, 19, 25, 28, 42, 49] {
            featureCheck(OptionKeyPolicy.matches(code: key, flags: flags))
        }
    }
    for key: Int64 in [36, 48, 51, 53, 57, 80, 102, 104, 123, 124, 125, 126] { featureCheck(!OptionKeyPolicy.matches(code: key, flags: both)) }
    for extra: CGEventFlags in [.maskCommand, .maskControl, .maskSecondaryFn] { featureCheck(!OptionKeyPolicy.matches(code: 25, flags: both.union(extra))) }
    featureCheck(!controller.handle(event(25, both), mode: .none, active: true))
    featureCheck(!controller.handle(event(25, both), mode: .english, active: false))
    current = english; featureCheck(!controller.handle(event(25, both), mode: .english, active: true))
    let letterKeys: [Int64] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17, 31, 32, 34, 35, 37, 38, 40, 45, 46]
    for source in [korean, english] {
        current = source
        for flags in [option, both, both.union(.maskAlphaShift)] {
            for down in [true, false] {
                for key in OptionKeyPolicy.printable {
                    let stroke = event(key, flags, down)
                    let expected = letterKeys.contains(key) ? flags.subtracting(.maskAlternate) : flags
                    featureCheck(!controller.handle(stroke, mode: .block, active: true) && stroke.flags == expected,
                        "Block only letter keys, preserving numbers, punctuation, space and keypad: \(key)")
                }
            }
        }
    }
    for extra: CGEventFlags in [.maskCommand, .maskControl, .maskSecondaryFn] {
        let shortcut = event(0, both.union(extra))
        featureCheck(!controller.handle(shortcut, mode: .block, active: true) && shortcut.flags == both.union(extra), "Block mode keeps shortcuts")
    }
    current = korean
    let keypadKeys: [Int64] = [65, 67, 69, 75, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92, 95]
    for key in keypadKeys {
        for flags in [option, both, option.union(.maskNumericPad), both.union([.maskNumericPad, .maskAlphaShift])] {
            featureCheck(!OptionKeyPolicy.matches(code: key, flags: flags), "Keypad must not start an English round trip")
            for repeated in [false, true] {
                let stroke = event(key, flags)
                stroke.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
                featureCheck(!controller.handle(stroke, mode: .english, active: true) && stroke.flags == flags,
                    "Keypad down/repeat must pass unchanged: \(key)")
            }
            let release = event(key, flags.subtracting(.maskAlternate), false)
            featureCheck(!controller.handle(release, mode: .english, active: true)
                && release.flags == flags.subtracting(.maskAlternate), "Keypad must retain its physical key-up")
        }
    }
    featureCheck(jobs.isEmpty && events.isEmpty && transitions.isEmpty && warnings.isEmpty,
        "Idle keypad input must not schedule, replay, switch or warn")
    for flags in [option, both] {
        for repeatKey in [false, true] {
            let grave = event(50, flags)
            grave.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
            featureCheck(!controller.handle(grave, mode: .english, active: true) && grave.flags == flags,
                "Korean Option-won must reach the native IME immediately, including repeats")
        }
        featureCheck(!controller.handle(event(50, [], false), mode: .english, active: true), "Native symbol keeps its physical key-up")
    }
    englishAvailable = false
    featureCheck(!controller.handle(event(50, option), mode: .english, active: true), "Native backtick needs no English source")
    featureCheck(!controller.handle(event(83, option), mode: .english, active: true), "Native keypad needs no English source")
    englishAvailable = true
    featureCheck(!controller.handle(event(0), mode: .english, active: true), "Native backtick must not leave an English dead key pending")
    featureCheck(!controller.busy && jobs.isEmpty && events.isEmpty && transitions.isEmpty && warnings.isEmpty,
        "Native symbols must not switch sources, queue input or warn")
    featureCheck(controller.handle(event(25, both), mode: .english, active: true))
    featureCheck(controller.handle(event(25, [], false), mode: .english, active: true))
    featureCheck(controller.handle(event(0), mode: .english, active: true))
    drain()
    featureCheck(current == korean && !controller.busy && transitions == ["en", "ko"])
    featureCheck(events.count == 3 && events[0].type == .keyDown && events[1].type == .keyUp)
    featureCheck(events[0].flags == both && events[2].getIntegerValueField(.keyboardEventKeycode) == 0)
    featureCheck(events[0].getIntegerValueField(.eventSourceUserData) == marker)
    featureCheck(!controller.handle(events[0], mode: .english, active: true), "No synthetic recursion")
    events.removeAll(); transitions.removeAll()
    for key: Int64 in [28, 19, 25] {
        featureCheck(controller.handle(event(key, option), mode: .english, active: true))
        featureCheck(controller.handle(event(key, option, false), mode: .english, active: true))
    }
    featureCheck(controller.handle(event(0), mode: .english, active: true))
    featureCheck(controller.handle(event(27, option), mode: .english, active: true))
    drain()
    featureCheck(transitions == ["en", "ko"], "Rapid Option strokes share one round trip")
    // An Option stroke behind waiting text is released with it, in order, for its own transaction.
    featureCheck(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [28, 28, 19, 19, 25, 25, 0, 27])
    events.removeAll(); transitions.removeAll()
    for (accent, base): (Int64, Int64) in [(14, 0), (32, 32), (34, 0), (45, 45), (14, 83)] {
        let baseFlags: [CGEventFlags] = base == 83 ? [[], .maskShift, option, both] : [[], .maskShift]
        for flags in baseFlags {
            featureCheck(controller.handle(event(accent, option), mode: .english, active: true))
            featureCheck(!controller.busy && transitions.isEmpty, "Dead keys wait for a composing stroke")
            featureCheck(controller.handle(event(accent, [], false), mode: .english, active: true))
            featureCheck(controller.handle(event(base, flags), mode: .english, active: true))
            featureCheck(controller.handle(event(base, flags, false), mode: .english, active: true))
            featureCheck(controller.handle(event(1), mode: .english, active: true))
            featureCheck(controller.handle(event(1, [], false), mode: .english, active: true))
            drain()
            featureCheck(current == korean && !controller.busy && transitions == ["en", "ko"])
            featureCheck(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [accent, accent, base, base, 1, 1],
                "Accent composition must precede the next Hangul stroke, including keypad continuation")
            featureCheck(events[2].flags == flags && events[3].flags == flags, "Composing letter preserves Shift")
            featureCheck(!controller.handle(event(base), mode: .english, active: true)
                && !controller.handle(event(base, [], false), mode: .english, active: true), "Accent must release the next plain key")
            events.removeAll(); transitions.removeAll()
        }
    }
    englishAvailable = false
    featureCheck(!controller.handle(event(25, both), mode: .english, active: true)); englishAvailable = true
    selectWorks = false
    _ = controller.handle(event(25, both), mode: .english, active: true); drain()
    featureCheck(!controller.busy && events.count == 2 && current == korean, "Failed switch replays original once")
    _ = controller.handle(event(25, [], false), mode: .english, active: true)
    selectWorks = true; selectedChanges = false; events.removeAll()
    _ = controller.handle(event(25, both), mode: .english, active: true); drain()
    featureCheck(!controller.busy && events.count == 2, "Missing source confirmation times out")
    _ = controller.handle(event(25, [], false), mode: .english, active: true)
    selectedChanges = true; events.removeAll(); canReturn = false
    _ = controller.handle(event(25, both), mode: .english, active: true)
    _ = controller.handle(event(0), mode: .english, active: true)
    drain()
    featureCheck(!controller.busy && current == english && events.count == 2, "Failed return must not inject queued Hangul in English")
    _ = controller.handle(event(25, [], false), mode: .english, active: true)
    canReturn = true; current = korean; events.removeAll()
    _ = controller.handle(event(25, both), mode: .english, active: true)
    _ = controller.handle(event(0), mode: .english, active: true)
    front = 99; controller.cancel(focusChanged: true); drain()
    featureCheck(events.isEmpty && !controller.busy, "Never replay queued text into a different app")
    featureCheck(!warnings.isEmpty)
    featureCheck(AppDelegate.sourceForID("io.gksdud.nonexistent-input-source") == nil, "Unavailable input sources must not crash")
    if let abc = AppDelegate.sourceForID("com.apple.keylayout.ABC"), let identity = AppDelegate.sourceIdentity(abc) {
        let owner = AppDelegate(engine: Engine(defaults: UserDefaults(suiteName: "io.gksdud.layout-read-test")!, discover: { [] }))
        let translate = owner.makeOptionInput().environment.deadState
        for (accent, base): (Int64, Int64) in [(14, 0), (32, 32), (34, 0), (45, 45), (14, 83)] {
            let pending = translate(identity, event(accent, option), 0) ?? 0
            featureCheck(pending != 0, "ABC accent must enter composition: \(accent)")
            for flags: CGEventFlags in [[], .maskShift] {
                featureCheck(translate(identity, event(base, flags), pending) == 0,
                    "A composed accent must release the following Hangul stroke")
            }
            featureCheck(translate(identity, event(accent, both), 0) == 0, "Option-Shift accent is a standalone mark")
        }
        featureCheck((translate(identity, event(50, option), 0) ?? 0) != 0, "ABC Option-grave is a dead key, unlike Korean Option-won")
    } else {
        print("SKIP: native ABC accent check (ABC input source is unavailable); simulated dead-key checks passed")
    }
    print("PASS: Option/Option-Shift printable keys, shortcut exclusions, block mode, ordered round trip, dead keys, source failures, focus cancellation, synthetic bypass")
}

// Opt-in native input probe: directs generated test keys only to its own window.
// It does not install a global event tap, touch HID mappings, or replace an app.
func probeOptionInput() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular); app.finishLaunching()
    guard AXIsProcessTrusted() else { throw NSError(domain: "probe", code: 1, userInfo: [NSLocalizedDescriptionKey: "Native input probe requires accessibility permission."]) }
    let previousApp = NSWorkspace.shared.frontmostApplication
    let savedSource = TISCopyCurrentKeyboardInputSource()!.takeRetainedValue()
    let suite = "io.gksdud.input-probe.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let delegate = AppDelegate(engine: Engine(defaults: defaults, discover: { [] }))
    let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 160), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    panel.title = "gksdud 특수문자 입력 실험"
    let text = NSTextView(frame: NSRect(x: 20, y: 20, width: 480, height: 110))
    text.font = .systemFont(ofSize: 24); panel.contentView!.addSubview(text)
    panel.center(); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(text); app.activate(ignoringOtherApps: true)
    func pump(_ duration: TimeInterval) {
        let end = Date(timeIntervalSinceNow: duration)
        while Date() < end {
            if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true) { app.sendEvent(event) }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        }
    }
    pump(0.5)
    guard panel.isKeyWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {
        panel.orderOut(nil); defaults.removePersistentDomain(forName: suite)
        throw NSError(domain: "probe", code: 4, userInfo: [NSLocalizedDescriptionKey: "Unlock the Mac and activate the test window before running the native input probe."])
    }
    var environment = delegate.makeOptionInput().environment
    environment.post = { $0.postToPid(getpid()) }
    var selections = 0
    let select = environment.select
    environment.select = { source in selections += 1; return select(source) }
    let controller = OptionInputController(environment: environment, marker: delegate.nativePulseMarker)
    controller.report = { print("PROBE notice: \($0)") }
    var mode = SpecialCharacterMode.english
    let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
        guard let cg = event.cgEvent else { return event }
        return controller.handle(cg, mode: mode, active: true) ? nil : NSEvent(cgEvent: cg)
    }
    defer {
        controller.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        _ = TISSelectInputSource(savedSource)
        panel.orderOut(nil); previousApp?.activate(options: [])
        defaults.removePersistentDomain(forName: suite)
    }
    guard let korean = delegate.availableSource("ko") else { throw NSError(domain: "probe", code: 2, userInfo: [NSLocalizedDescriptionKey: "Korean input source is unavailable."]) }
    func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            event.flags = flags
            if OptionKeyPolicy.keypad.contains(Int64(code)) { event.flags.insert(.maskNumericPad) }
            event.postToPid(getpid())
        }
    }
    var passed = 0
    let keypadCases: [(CGKeyCode, String)] = [(65, "."), (67, "*"), (69, "+"), (75, "/"), (78, "-"), (81, "="),
        (82, "0"), (83, "1"), (84, "2"), (85, "3"), (86, "4"), (87, "5"), (88, "6"), (89, "7"), (91, "8"), (92, "9")]
    var cases: [(CGKeyCode, CGEventFlags, String)] = [(25, [.maskAlternate, .maskShift], "·"), (28, [.maskAlternate], "•"), (19, [.maskAlternate], "™"), (27, [.maskAlternate], "–"), (27, [.maskAlternate, .maskShift], "—"), (8, [.maskAlternate], "ç"), (50, [.maskAlternate], "`"), (50, [.maskAlternate, .maskShift], "~")]
    for (code, symbol) in keypadCases {
        cases.append((code, [.maskAlternate], symbol))
        cases.append((code, [.maskAlternate, .maskShift], symbol))
    }
    for (code, flags, symbol) in cases {
        text.inputContext?.discardMarkedText(); text.string = ""
        panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(text); app.activate(ignoringOtherApps: true); pump(0.1)
        let selectionResult = TISSelectInputSource(korean); pump(0.2)
        guard selectionResult == noErr, environment.current()?.language.hasPrefix("ko") == true,
              panel.isKeyWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {
            throw NSError(domain: "probe", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not prepare an active Korean input context."])
        }
        key(15); pump(0.03); key(40); pump(0.03)
        let before = selections
        key(code, flags)
        // Deliberately queue the next Hangul syllable before the 60 ms return.
        pump(0.01); key(1); key(40); pump(0.5)
        let expected = "가\(symbol)나"
        let ok = text.string == expected && environment.current()?.language.hasPrefix("ko") == true
            && (!keypadCases.contains(where: { $0.0 == code }) || selections == before)
        if ok { passed += 1 }
        print("PROBE \(ok ? "PASS" : "FAIL"): expected=\(expected), actual=\(text.string), returned=\(environment.current()?.language ?? "nil")")
    }
    let accentCases: [(CGKeyCode, CGKeyCode, CGEventFlags, String)] = [
        (14, 0, [], "가á나"), (32, 32, [], "가ü나"), (34, 0, [], "가â나"), (45, 45, [], "가ñ나"),
        (14, 0, .maskShift, "가Á나"), (32, 32, .maskShift, "가Ü나"), (34, 0, .maskShift, "가Â나"), (45, 45, .maskShift, "가Ñ나"),
        (14, 83, [], "가´1나"), (14, 83, .maskAlternate, "가´1나")]
    for (accentKey, baseKey, flags, expected) in accentCases {
        text.inputContext?.discardMarkedText(); text.string = ""
        panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(text); app.activate(ignoringOtherApps: true); pump(0.1)
        let selectionResult = TISSelectInputSource(korean); pump(0.2)
        guard selectionResult == noErr, environment.current()?.language.hasPrefix("ko") == true,
              panel.isKeyWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {
            throw NSError(domain: "probe", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not prepare an active Korean input context."])
        }
        key(15); pump(0.03); key(40); pump(0.03)
        key(accentKey, [.maskAlternate]); pump(0.03); key(baseKey, flags)
        pump(0.01); key(1); key(40); pump(0.5)
        let ok = text.string == expected && environment.current()?.language.hasPrefix("ko") == true
        if ok { passed += 1 }
        print("PROBE \(ok ? "PASS" : "FAIL"): expected=\(expected), actual=\(text.string), returned=\(environment.current()?.language ?? "nil")")
    }
    for rapidMode in [SpecialCharacterMode.english, .block] {
        controller.cancel(); mode = rapidMode
        text.inputContext?.discardMarkedText(); text.string = ""
        let selected = TISSelectInputSource(korean); pump(0.2)
        guard selected == noErr, environment.current()?.language.hasPrefix("ko") == true,
              panel.isKeyWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {
            throw NSError(domain: "probe", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not prepare the rapid-symbol input context."])
        }
        key(15); key(40); pump(0.03)
        for _ in 0..<10 { key(50, [.maskAlternate]) }
        key(1); key(40); pump(0.3)
        let expected = "가" + String(repeating: "`", count: 10) + "나"
        let ok = text.string == expected && !controller.busy && environment.current()?.language.hasPrefix("ko") == true
        if ok { passed += 1 }
        print("PROBE \(ok ? "PASS" : "FAIL"): rapid backticks mode=\(mode), expected=\(expected), actual=\(text.string)")
    }
    guard let english = delegate.availableSource("en") else { throw NSError(domain: "probe", code: 2, userInfo: [NSLocalizedDescriptionKey: "English input source is unavailable."]) }
    let blockCases: [(CGKeyCode, CGEventFlags, Bool)] = [(0, [.maskAlternate], true), (0, [.maskAlternate, .maskShift], true),
        (14, [.maskAlternate], true), (19, [.maskAlternate], false), (50, [.maskAlternate], false), (42, [.maskAlternate], false)]
    for source in [korean, english] {
        for (code, flags, letter) in blockCases {
            var expected = ""
            for reference in [true, false] {
                controller.cancel(); mode = reference ? .none : .block
                text.inputContext?.discardMarkedText(); text.string = ""
                let selected = TISSelectInputSource(source); pump(0.2)
                guard selected == noErr, environment.current() == AppDelegate.sourceIdentity(source),
                      panel.isKeyWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {
                    throw NSError(domain: "probe", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not prepare the block-mode input context."])
                }
                key(code, reference && letter ? flags.subtracting(.maskAlternate) : flags)
                pump(0.03); key(49); pump(0.1)
                if reference { expected = text.string; continue }
                let ok = !expected.isEmpty && text.string == expected && environment.current() == AppDelegate.sourceIdentity(source)
                if ok { passed += 1 }
                print("PROBE \(ok ? "PASS" : "FAIL"): block key=\(code), source=\(environment.current()?.language ?? "nil"), expected=\(expected), actual=\(text.string)")
            }
        }
    }
    let total = cases.count + accentCases.count + 2 + blockCases.count * 2
    print("PROBE RESULT: \(passed)/\(total) native AppKit cases")
    guard passed == total else { throw NSError(domain: "probe", code: 3, userInfo: [NSLocalizedDescriptionKey: "Native input expectations failed."]) }
}

// Drives the running gksdud with HID-level keys from a second instance, then reads the input source and the Caps Lock lock.
// Launch the test app from build.sh, signed like the installed one, so it has gksdud's Accessibility permission:
// open -n -W --stdout <file> <test app> --args --probe-escape
// It needs ESC to English on in the running app. Keys go only while this probe's window is frontmost.
// A physical Caps Lock press cannot be generated: posted Caps Lock events do not toggle the lock.
func probeEscape() throws {
    func failure(_ code: Int, _ message: String) -> NSError { NSError(domain: "probe", code: code, userInfo: [NSLocalizedDescriptionKey: message]) }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular); app.finishLaunching()
    guard AXIsProcessTrusted() else { throw failure(1, "Launch the gksdud bundle with open -n so the probe has its accessibility permission.") }
    // The running app's settings, read only.
    let saved = UserDefaults.standard
    let target = switchTargets.first { $0.name == saved.string(forKey: "target") } ?? targets[6]
    guard NSRunningApplication.runningApplications(withBundleIdentifier: UpdateValidation.identifier).contains(where: { $0.processIdentifier != getpid() }),
          saved.object(forKey: "active") == nil || saved.bool(forKey: "active"), saved.bool(forKey: "escapeToEnglish") else {
        throw failure(2, "Run gksdud with ESC to English turned on first.")
    }
    let suite = "io.gksdud.escape-probe.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let delegate = AppDelegate(engine: Engine(defaults: defaults, discover: { [] }))
    guard let korean = delegate.availableSource("ko"), let english = delegate.availableSource("en") else {
        defaults.removePersistentDomain(forName: suite); throw failure(3, "Korean and English input sources are required.")
    }
    func lock() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0, state = false
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS else { return false }
        defer { IOServiceClose(connection) }
        IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &state)
        return state
    }
    // ESC in a text view would open completions, so ESC cases send it to a plain view.
    final class KeySink: NSView {
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {}
    }
    let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = "gksdud ESC 실험"
    let text = NSTextView(frame: NSRect(x: 10, y: 10, width: 400, height: 100)), sink = KeySink(frame: .zero)
    text.font = .systemFont(ofSize: 24); panel.contentView!.addSubview(text); panel.contentView!.addSubview(sink)
    let previousApp = NSWorkspace.shared.frontmostApplication
    let savedSource = TISCopyCurrentKeyboardInputSource()!.takeRetainedValue()
    // The English case the running app remembers shows in English once it has restored it.
    _ = TISSelectInputSource(english); RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.6))
    let englishCase = lock()
    defer {
        // The running app ignores software lock changes, and a posted Caps Lock event does not toggle the lock. So the lock
        // is set directly, and a Caps Lock event only its tap reads sets the case it remembers.
        _ = TISSelectInputSource(english); RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.6))
        try? setCapsLock(englishCase)
        if let caps = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_CapsLock), keyDown: true) {
            caps.type = .flagsChanged; caps.flags = englishCase ? .maskAlphaShift : []; caps.post(tap: .cghidEventTap)
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        _ = TISSelectInputSource(savedSource); RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.6))
        panel.orderOut(nil); previousApp?.activate(options: [])
        defaults.removePersistentDomain(forName: suite)
    }
    func pump(_ duration: TimeInterval) {
        let end = Date(timeIntervalSinceNow: duration)
        while Date() < end {
            if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true) { app.sendEvent(event) }
        }
    }
    func frontmost() -> Bool { panel.isKeyWindow && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() }
    // Through the HID stream, so the running gksdud's tap and the system shortcut see it. Posted flags also become the
    // session's flags, so they carry the Caps Lock lock.
    func post(_ code: Int, hold: TimeInterval = 0) throws {
        guard frontmost() else { throw failure(4, "The probe window lost focus; no more keys were sent.") }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
            if lock() { event.flags.insert(.maskAlphaShift) }
            event.post(tap: .cghidEventTap)
            if down && hold > 0 { pump(hold) }
        }
    }
    // Waits out the running app's Caps Lock checks after the source change before setting the lock.
    func prepare(_ source: TISInputSource, caps: Bool, responder: NSResponder) throws {
        panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(responder); app.activate(ignoringOtherApps: true)
        _ = TISSelectInputSource(source); pump(0.6)
        // setCapsLock's immediate readback can lag here; the lock is checked below after a pause.
        try? setCapsLock(caps); pump(0.2)
        guard frontmost(), delegate.currentLanguage == delegate.language(source), lock() == caps else {
            throw failure(5, "Could not prepare \(delegate.language(source)) with Caps Lock \(caps ? "on" : "off").")
        }
    }
    var passed = 0, total = 0
    func expect(_ name: String, _ language: String, caps: Bool) {
        let actual = delegate.currentLanguage, actualCaps = lock()
        let ok = actual.hasPrefix(language) && actualCaps == caps
        total += 1; if ok { passed += 1 }
        print("PROBE \(ok ? "PASS" : "FAIL"): \(name), expected=\(language) Caps Lock \(caps), actual=\(actual) Caps Lock \(actualCaps)")
    }
    try prepare(korean, caps: false, responder: sink)
    try post(kVK_Escape); pump(0.8)
    expect("ESC in Korean", "en", caps: false)
    try prepare(english, caps: true, responder: sink)
    try post(kVK_Escape); pump(0.8)
    expect("ESC in English uppercase", "en", caps: false)
    // The switch key's pulse is still on its way when ESC arrives; a second pulse would return to Korean.
    try prepare(korean, caps: false, responder: sink)
    try post(target.keyCode); try post(kVK_Escape); pump(0.8)
    expect("Korean/English key right before ESC", "en", caps: false)
    // 2-Set Korean types Hangul whatever the lock, so showing the English case in Korean is safe.
    try prepare(korean, caps: true, responder: text)
    text.string = ""
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_R), keyDown: down)!
        event.flags = .maskAlphaShift; event.postToPid(getpid())
    }
    pump(0.3); text.unmarkText()
    total += 1; if text.string == "ㄱ" { passed += 1 }
    print("PROBE \(text.string == "ㄱ" ? "PASS" : "FAIL"): Caps Lock in Korean, expected=ㄱ, actual=\(text.string)")
    // Preservation remembers English uppercase; ESC still ends lowercase, even when the frontmost app changes meanwhile.
    // Last, since the probe gives up focus.
    for activation in [false, true] {
        // With long press on, a switch keeps the remembered case, so a hold sets it instead.
        if saved.bool(forKey: "longPressCapsLock") {
            try prepare(english, caps: false, responder: sink)
            // A hold toggles the remembered case, which may already be uppercase.
            for _ in 0..<2 where !lock() { try post(target.keyCode, hold: 0.7); pump(0.5) }
        } else {
            try prepare(english, caps: true, responder: sink)
        }
        guard delegate.currentLanguage.hasPrefix("en"), lock() else { throw failure(6, "Could not reach English uppercase.") }
        try post(target.keyCode); pump(0.8)
        guard delegate.currentLanguage.hasPrefix("ko") else { throw failure(6, "The switch key did not reach Korean.") }
        try post(kVK_Escape)
        if activation { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate(options: []) }
        pump(0.8)
        expect(activation ? "ESC while another app activates" : "ESC over remembered uppercase", "en", caps: false)
    }
    print("PROBE RESULT: \(passed)/\(total) ESC and Caps Lock cases")
    guard passed == total else { throw failure(7, "ESC expectations failed.") }
}

func runUpdateInstallTests() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gksdud-installer-test-\(UUID().uuidString)")
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let installed = root.appendingPathComponent("Installed.app"), candidate = root.appendingPathComponent("Candidate.app")
    func writeBundle(_ url: URL, _ value: String) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try value.write(to: url.appendingPathComponent("version"), atomically: true, encoding: .utf8)
    }
    func version(_ url: URL) -> String { try! String(contentsOf: url.appendingPathComponent("version"), encoding: .utf8) }
    func rejected(_ action: () throws -> Void) { do { try action(); preconditionFailure("Expected rejection") } catch {} }
    try writeBundle(installed, "old"); try writeBundle(candidate, "new")
    rejected { try AppReplacement.replace(installed: installed, candidate: candidate, validate: { _, _ in throw UpdateFailure("invalid signature") }, launch: { _ in preconditionFailure() }) }
    featureCheck(version(installed) == "old", "Validate before moving the installed app")
    rejected { try AppReplacement.replace(installed: installed, candidate: candidate, validate: { _, _ in }, launch: { _ in }, move: { from, to in
        if from.lastPathComponent.hasPrefix(".gksdud-update-") { throw UpdateFailure("move failed") }
        try fm.moveItem(at: from, to: to)
    }) }
    featureCheck(version(installed) == "old", "Failed replacement restores the old path")
    var launches: [String] = []
    rejected { try AppReplacement.replace(installed: installed, candidate: candidate, validate: { _, _ in }, launch: { url in
        launches.append(version(url)); if version(url) == "new" { throw UpdateFailure("launch failed") }
    }) }
    featureCheck(version(installed) == "old" && launches == ["new", "old"], "Failed launch rolls back and restarts the old bundle")
    try AppReplacement.replace(installed: installed, candidate: candidate, validate: { new, old in featureCheck(version(new) == "new" && version(old) == "old") }, launch: { featureCheck(version($0) == "new") })
    featureCheck(version(installed) == "new" && version(candidate) == "new")
    let remaining = try fm.contentsOfDirectory(atPath: root.path)
    featureCheck(remaining.allSatisfy { !$0.hasPrefix(".gksdud-") })
    let archive = root.appendingPathComponent("test.zip")
    try Data("abc".utf8).write(to: archive)
    let valid = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  test.zip\n"
    try UpdateValidation.checksum(archive, text: valid, name: "test.zip")
    rejected { try UpdateValidation.checksum(archive, text: valid + valid, name: "test.zip") }
    rejected { try UpdateValidation.checksum(archive, text: valid, name: "other.zip") }
    try Data("tampered".utf8).write(to: archive)
    rejected { try UpdateValidation.checksum(archive, text: valid, name: "test.zip") }
    let names = "gksdud.app/\ngksdud.app/Contents/MacOS/gksdud\n"
    let listing = "drwxr-xr-x  2.1 unx 0 bx stor 00-Sep-00 00:00 gksdud.app/\n-rwxr-xr-x  2.1 unx 42 bx defN 00-Sep-00 00:00 gksdud.app/Contents/MacOS/gksdud\n"
    try UpdateValidation.archiveNames(names, listing: listing, app: "gksdud.app")
    rejected { try UpdateValidation.archiveNames("gksdud.app/../../escape", listing: listing, app: "gksdud.app") }
    rejected { try UpdateValidation.archiveNames("/gksdud.app/file", listing: listing, app: "gksdud.app") }
    rejected { try UpdateValidation.archiveNames(names, listing: listing.replacingOccurrences(of: "-rwx", with: "lrwx"), app: "gksdud.app") }
    rejected { try UpdateValidation.archiveNames(names, listing: listing.replacingOccurrences(of: "42 bx", with: "999999999 bx"), app: "gksdud.app") }
    rejected { try UpdateValidation.archiveNames(names, listing: listing, app: "gksdud-dev.app") }
    var release = AppRelease(tag_name: "v1.3.0", html_url: "https://github.com/codingnoye/gksdud/releases/tag/v1.3.0", body: nil, draft: false, prerelease: false)
    release.assets = [ReleaseAsset(name: "test.zip", browser_download_url: "https://github.com/codingnoye/gksdud/releases/download/v1.3.0/test.zip", size: 100)]
    let assetURL = try release.assetURL(named: "test.zip", limit: 100)
    featureCheck(assetURL.host == "github.com")
    rejected { _ = try release.assetURL(named: "test.zip", limit: 99) }
    release.assets = [ReleaseAsset(name: "test.zip", browser_download_url: "https://evil.test/test.zip", size: 100)]
    rejected { _ = try release.assetURL(named: "test.zip", limit: 100) }
    rejected { _ = try UpdateValidation.installedRequirement(candidate) }
    featureCheck(UpdateValidation.legacy != nil && UpdateValidation.developerID != nil)
    let moves = try UpdateValidation.movesToDeveloperID(Bundle.main.bundleURL, UpdateValidation.signedCode(Bundle.main.bundleURL))
    featureCheck(!moves, "A build without the team's Developer ID signature is not a move to Developer ID")
    let suite = "io.gksdud.permission-reset-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var resets: [String] = [], failing: Set<String> = [], allowed = false, checks = 0
    let forget = { (developerID: Bool) -> Bool in
        UpdateValidation.forgetSelfSignedPermissions(defaults: defaults, developerID: developerID, trusted: { checks += 1; return allowed }) {
            resets.append($0); return !failing.contains($0)
        }
    }
    featureCheck(!forget(true) && resets.isEmpty, "A first installation has no old permission")
    defaults.removeObject(forKey: "permissions.developerID"); defaults.set(Date(), forKey: "updates.nextCheck")
    featureCheck(!forget(false) && resets.isEmpty)
    featureCheck(forget(true) && resets == ["Accessibility", "PostEvent"] && checks == 0, "Not asked whether it is allowed before the removal")
    featureCheck(forget(true) && forget(true) && resets.count == 2, "Removed once, asked again on every launch until it is given")
    allowed = true
    featureCheck(!forget(true) && resets.count == 2)
    allowed = false
    featureCheck(!forget(true), "Not again once given, even when taken away later")
    featureCheck(!forget(false) && resets.count == 2)
    featureCheck(forget(true) && resets.count == 4, "Again after a self-signed build ran, as a rollback or a downgrade")
    defaults.set(false, forKey: "permissions.developerID"); failing = ["Accessibility", "PostEvent"]
    featureCheck(forget(true) && resets.count == 6, "Asked even when the removal failed")
    failing = ["PostEvent"]
    featureCheck(forget(true) && resets.suffix(2) == ["Accessibility", "PostEvent"], "A failed removal is tried again on the next launch")
    allowed = true
    featureCheck(!forget(true) && resets.suffix(1) == ["PostEvent"], "Only the one still left")
    failing = []
    featureCheck(!forget(true) && !forget(true) && resets.count == 10, "Until it is removed")
    resets = []
    defaults.set(["Accessibility", "PostEvent"], forKey: "permissions.reset")
    UpdateValidation.forgetUnusablePermissions(defaults: defaults, trusted: { true }) { resets.append($0); return true }
    featureCheck(resets.isEmpty && defaults.stringArray(forKey: "permissions.reset")?.count == 2, "A permission that applies is kept")
    UpdateValidation.forgetUnusablePermissions(defaults: defaults, trusted: { false }) { resets.append($0); return $0 == "Accessibility" }
    featureCheck(resets == ["Accessibility", "PostEvent"], "Asking without it removes what is left, whatever the record says")
    featureCheck(defaults.stringArray(forKey: "permissions.reset") == ["PostEvent"], "Removed here, not again on the next launch")
    defaults.removeObject(forKey: "permissions.reset")
    UpdateValidation.forgetUnusablePermissions(defaults: defaults, trusted: { false }) { _ in false }
    featureCheck(defaults.object(forKey: "permissions.reset") == nil, "Nothing to retry is recorded from here")
    // Real children: timeout must reap the process before replacement can roll back.
    for arguments in [["5"], ["-c", "trap '' TERM; exec /bin/sleep 5"]] {
        var pid: pid_t = 0
        rejected {
            try UpdateProcessLauncher.launch(executable: URL(fileURLWithPath: arguments.count == 1 ? "/bin/sleep" : "/bin/sh"), arguments: arguments, timeout: 0.1, settle: 0) {
                pid = $0.processIdentifier; return false
            }
        }
        featureCheck(pid > 1 && kill(pid, 0) == -1 && errno == ESRCH, "Timeout must leave no live child, including one ignoring SIGTERM")
    }
    rejected { try UpdateProcessLauncher.launch(executable: URL(fileURLWithPath: "/usr/bin/false"), timeout: 0.1, settle: 0.05, ready: { _ in true }) }
    let child = try UpdateProcessLauncher.launch(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"], timeout: 0.2, settle: 0.05, ready: { _ in true })
    featureCheck(child.isRunning)
    try UpdateProcessLauncher.stop(child)
    var rollbackSawDeadChild = false, failedPID: pid_t = 0
    rejected {
        try AppReplacement.replace(installed: installed, candidate: candidate, validate: { _, _ in }, launch: { _ in
            if failedPID == 0 {
                try UpdateProcessLauncher.launch(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"], timeout: 0.05, settle: 0) { failedPID = $0.processIdentifier; return false }
            } else { rollbackSawDeadChild = kill(failedPID, 0) == -1 && errno == ESRCH }
        })
    }
    featureCheck(rollbackSawDeadChild, "Old app relaunch waits for timed-out child termination")
    print("PASS: launch readiness, early exit, timeout termination, SIGKILL fallback, child exit before rollback")
    print("PASS: archive checksums/paths/link and size rejection, release asset origin, validation before replacement, move/launch rollback, successful replacement")
}

// The other app of the instance lock tests: holds the lock as an app of `session`, says so, and waits to be ended or quits
// after a while.
func holdInstanceLock(_ file: URL, session: au_asid_t, ignoringTermination: Bool, releaseAfter: TimeInterval) {
    if ignoringTermination { signal(SIGTERM, SIG_IGN) }
    featureCheck(InstanceLock.claim(file, session: session, settle: 0.1, inLogin: { true }))
    print("locked"); fflush(stdout)
    Thread.sleep(forTimeInterval: releaseAfter)
}

// The pid holding the lock, 0 when it is free; asked from another process, as a process never sees its own lock.
func printInstanceLockHolder(_ file: URL) {
    let opened = open(file.path, O_RDWR)
    var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
    let held = opened >= 0 && fcntl(opened, F_GETLK, &lock) == 0 && lock.l_type != F_UNLCK
    print(held ? lock.l_pid : 0)
}

func runInstanceLockTests() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gksdud-instance-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let here = InstanceLock.session, ended = here &+ 1
    func run(_ arguments: [String], as executable: URL? = Bundle.main.executableURL) throws -> (Process, Pipe) {
        let process = Process(), output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        return (process, output)
    }
    // Real children, as a process never conflicts with a lock of its own.
    func holder(_ label: String, session: au_asid_t, _ options: [String] = [], as executable: URL? = Bundle.main.executableURL) throws -> (URL, Process) {
        let file = root.appendingPathComponent("\(label)/instance.lock")
        let (process, output) = try run(["--hold-instance-lock", file.path, String(session)] + options, as: executable)
        featureCheck(String(data: output.fileHandleForReading.availableData, encoding: .utf8) == "locked\n", "The other app holds the lock first")
        return (file, process)
    }
    func lockHolder(_ file: URL) throws -> pid_t {
        let (process, output) = try run(["--instance-lock-holder", file.path])
        process.waitUntilExit()
        return pid_t(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }
    let (file, other) = try holder("session", session: here)
    let left = !InstanceLock.claim(file, settle: 0.1)
    let kept = try lockHolder(file)
    featureCheck(left && other.isRunning && kept == other.processIdentifier, "A launch beside an app in this session leaves it running")
    other.terminate(); other.waitUntilExit()

    let (endedFile, leftover) = try holder("ended", session: ended)
    featureCheck(!InstanceLock.claim(endedFile, inLogin: { false }) && leftover.isRunning, "A launch outside the login session ends no app")
    featureCheck(InstanceLock.claim(endedFile, inLogin: { true }))
    leftover.waitUntilExit()
    featureCheck(leftover.terminationReason == .uncaughtSignal && leftover.terminationStatus == SIGTERM, "An app of an ended session is ended as a logout would end it")
    // Read last, as closing any descriptor of the file gives this process's lock up.
    let taken = try lockHolder(endedFile), record = try String(contentsOf: endedFile, encoding: .utf8)
    featureCheck(taken == getpid() && record == "\(getpid()) \(here)\n", "This launch takes the lock and writes down its session")
    InstanceLock.release()

    let (stubbornFile, stubborn) = try holder("stubborn", session: ended, ["--ignore-termination"])
    featureCheck(InstanceLock.claim(stubbornFile, patience: 1, inLogin: { true }))
    stubborn.waitUntilExit()
    featureCheck(stubborn.terminationReason == .uncaughtSignal && stubborn.terminationStatus == SIGKILL, "One ignoring SIGTERM does not keep the lock")
    let killed = try lockHolder(stubbornFile)
    featureCheck(killed == getpid())
    InstanceLock.release()

    let (quitting, quitter) = try holder("quitting", session: here, ["--release-after", "0.3"])
    featureCheck(InstanceLock.claim(quitting), "An app quitting leaves the lock to the next")
    quitter.waitUntilExit()
    featureCheck(quitter.terminationReason == .exit, "and is not signalled")
    InstanceLock.release()

    // A holder whose record is someone else's, as when it has not written its own yet.
    let (unsaid, silent) = try holder("unsaid", session: ended)
    try "1 \(ended)\n".write(to: unsaid, atomically: false, encoding: .utf8)
    featureCheck(!InstanceLock.claim(unsaid, inLogin: { true }) && silent.isRunning, "One that does not say where it runs is left alone")
    silent.terminate(); silent.waitUntilExit()

    // A hard link of another name: a copy out of the bundle is not run once signed with a Developer ID, and a process run
    // through a symbolic link keeps the name it points to. None across volumes.
    let stranger = root.appendingPathComponent("stranger")
    if (try? FileManager.default.linkItem(at: Bundle.main.executableURL!, to: stranger)) != nil {
        let (strangerFile, foreign) = try holder("foreign", session: ended, as: stranger)
        featureCheck(!InstanceLock.claim(strangerFile, inLogin: { true }) && foreign.isRunning, "Another program holding the file is not signalled")
        foreign.terminate(); foreign.waitUntilExit()
    }
    print("PASS: instance lock left to an app of this session or one not saying where it runs, taken from one quitting or of an ended session (SIGTERM, SIGKILL), none ended from outside the login session or not gksdud")
}

func runPrereleaseTests() {
    let suite = "io.gksdud.channel-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    func release(_ tag: String, pre: Bool = true, draft: Bool = false) -> AppRelease {
        AppRelease(tag_name: tag, html_url: "https://github.com/codingnoye/gksdud/releases/tag/\(tag)", body: "### 요약\n- \(tag)", draft: draft, prerelease: pre,
                   assets: [ReleaseAsset(name: "gksdud-\(tag.drop { !$0.isNumber }).zip", browser_download_url: "", size: 1)])
    }
    let preview = release("v1.3.0.1"), canary = release("v1.3.0.1.5")
    featureCheck(preview.channel == .prerelease && preview.versionString == "1.3.0.1" && preview.archiveName == "gksdud-1.3.0.1.zip")
    featureCheck(canary.channel == .canary && canary.versionString == "1.3.0.1.5" && canary.archiveName == "gksdud-1.3.0.1.5.zip", "Canary is the same app")
    featureCheck(preview.isNewer(than: "1.2.0") && preview.isNewer(than: "1.3.0") && !preview.isNewer(than: "1.3.0.1") && canary.isNewer(than: "1.3.0.1"))
    featureCheck(!release("v1.3.0.1", pre: false).isNewer(than: "1.2.0.1") && !release("v1.3.0.1.1", pre: false).isNewer(than: "1.2.0.1")
        && !release("v1.3.0").isNewer(than: "1.2.0") && !release("v1.3.0.0").isNewer(than: "1.2.0.1") && !release("v1.3.0.1.0").isNewer(than: "1.2.0.1")
        && !release("pre-v1.3.0.1").isNewer(than: "1.2.0.1") && !release("canary-v1.3.0.1.1").isNewer(than: "1.2.0.1"),
        "Prereleases are GitHub prereleases with four fields, canary releases with five, stable releases neither; old pre- and canary- tags are not read")
    featureCheck(release("v1.3.0.2").isNewer(than: "1.3.0.1.5") && !canary.isNewer(than: "1.3.0.2"), "A canary between the prereleases around it")
    featureCheck(UpdateChannel.allCases.map(\.rawValue) == CLI.channelNames && [BuildKind.dev, .canary, .prerelease, .stable].map(\.displayName) == ["gksdud-DEV", "gksdud-CAN", "gksdud", "gksdud"]
        && [BuildKind.dev, .canary, .prerelease, .stable].map(\.channel) == [.canary, .canary, .prerelease, .stable], "A local build counts as canary")
    var completion: ((Data?, URLResponse?, Error?) -> Void)?, requests = 0
    func checker(_ installed: String, _ channel: UpdateChannel? = nil) -> UpdateChecker {
        UpdateChecker(defaults: defaults, installedVersion: installed, channel: channel, developerID: true, fetch: { request, done in
            featureCheck(request.url?.path == "/repos/codingnoye/gksdud/releases" && request.url?.query == "per_page=100")
            requests += 1; completion = done
        })
    }
    func respond(_ checker: UpdateChecker, _ releases: [AppRelease]) {
        checker.check(force: true)
        completion?(try! JSONEncoder().encode(releases), HTTPURLResponse(url: URL(string: "https://api.github.com")!, statusCode: 200, httpVersion: nil, headerFields: nil), nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    let all = [release("v1.3.1", pre: false), release("v1.3.0.1.9"), release("v1.3.0.2"), release("v1.3.0.1"), release("v1.3.0", pre: false),
               release("canary-v1.4.0"), release("v1.3.0.1.4", draft: true), release("pre-v1.2.0")]
    let stable = checker("1.3.0", .stable)
    respond(stable, all)
    featureCheck(stable.pending.map(\.tag_name) == ["v1.3.1"] && stable.announced?.tag_name == "v1.3.1" && stable.error == nil, "Stable takes stable releases only")
    let pre = checker("1.3.0.1", .prerelease)
    featureCheck(pre.pending.map(\.tag_name) == ["v1.3.1", "v1.3.0.2"] && pre.available?.tag_name == "v1.3.1" && pre.announced?.tag_name == "v1.3.1",
        "Prerelease takes the higher of a newer prerelease and stable release, from the releases of every channel kept")
    respond(pre, [release("v1.3.0.2"), release("v1.3.0.1.9"), release("v1.3.0", pre: false)])
    featureCheck(pre.available?.tag_name == "v1.3.0.2" && pre.available?.archiveName == "gksdud-1.3.0.2.zip" && pre.announced == nil,
        "Then the next prerelease, which the menu bar leaves alone")
    let fromCanary = checker("1.3.0.1.5", .prerelease)
    respond(fromCanary, all)
    featureCheck(fromCanary.pending.map(\.tag_name) == ["v1.3.1", "v1.3.0.2"], "A canary build moved to prerelease takes the next prerelease")
    let canaryChecker = checker("1.3.0.1", .canary)
    featureCheck(canaryChecker.pending.map(\.tag_name) == ["v1.3.0.1.9"] && canaryChecker.announced?.tag_name == "v1.3.0.1.9", "Canary takes canary releases only")
    func commit(_ hash: String) -> String { "[\(hash)](https://github.com/codingnoye/gksdud/commit/\(hash)00000000)" }
    var commits = release("v1.3.0.1.12")
    commits = AppRelease(tag_name: commits.tag_name, html_url: commits.html_url, body: "### 요약\n- \(commit("abc1234")) [FEAT] 업데이트 채널 (#81)\n- \(commit("def5678")) [문서](https://example.com/x) 오타 수정\n\n### 카나리아\n설치 안내",
                         draft: false, prerelease: true)
    respond(canaryChecker, [commits, release("v1.3.0.1.9", pre: true), release("v1.3.1", pre: false)])
    let shown = AppRelease.links(canaryChecker.summary)
    featureCheck(shown.text == "abc1234 [FEAT] 업데이트 채널 (#81)\ndef5678 문서 오타 수정\nv1.3.0.1.9", "A canary shows its commits, hash and title, not its version: \(shown.text)")
    featureCheck(shown.links.map(\.url.absoluteString) == ["https://github.com/codingnoye/gksdud/commit/abc123400000000", "https://github.com/codingnoye/gksdud/commit/def567800000000"])
    featureCheck(release("v1.3.0.1.3", pre: true).commits == ["v1.3.0.1.3"] && AppRelease(tag_name: "v1.3.0.1.3", html_url: "", body: nil, draft: false, prerelease: true).commits == ["v1.3.0.1.3"])
    respond(canaryChecker, [release("v1.3.1", pre: false), release("v1.3.0.2")])
    featureCheck(canaryChecker.available == nil && canaryChecker.error == nil, "No canary release yet is not an error")
    // A stable release installed on prerelease keeps taking prereleases; the channel chosen is kept.
    featureCheck(checker("1.3.1").channel == BuildKind.current.channel, "The build's own channel until one is chosen")
    pre.keepChannel()
    featureCheck(checker("1.3.1").channel == .prerelease)
    let chosen = checker("1.3.1")
    requests = 0
    var changes = 0
    chosen.onChange = { changes += 1 }
    chosen.select(.canary)
    featureCheck(chosen.channel == .canary && checker("1.3.1").channel == .canary && requests == 1 && changes >= 1, "Choosing checks again")
    chosen.select(.canary)
    featureCheck(requests == 1, "The same channel again is nothing to do")
    // A self-signed build takes the Apple-signed build of its own version; a local build, numbered like that canary, does not.
    var signedCanary = release("v1.3.0.1.9")
    signedCanary.assets = [ReleaseAsset(name: "gksdud-1.3.0.1.9.zip", browser_download_url: "", size: 1)]
    defaults.set(try! JSONEncoder().encode([signedCanary]), forKey: "updates.cache")
    featureCheck(UpdateChecker(defaults: defaults, installedVersion: "1.3.0.1.9", channel: .canary, build: .canary, developerID: false).available != nil
        && UpdateChecker(defaults: defaults, installedVersion: "1.3.0.1.9", channel: .canary, build: .dev, developerID: false).available == nil)
    featureCheck([("dev", "2.0.1.3.7"), ("canary", "2.0.1.3.7"), (nil, "2.0.1.2"), (nil, "2.0.1"), ("other", "2.0.1"), (nil, nil)].map { BuildKind(channel: $0, version: $1) }
        == [.dev, .canary, .prerelease, .stable, .stable, .stable], "The build from Info.plist")
    // Prerelease and canary builds keep their channel from the first launch; stable and local builds do not.
    for (build, kept) in [(BuildKind.prerelease, "prerelease"), (.canary, "canary"), (.stable, nil), (.dev, nil)] as [(BuildKind, String?)] {
        defaults.removeObject(forKey: "updates.channel")
        let launched = UpdateChecker(defaults: defaults, installedVersion: "1.3.0.1", build: build)
        featureCheck(defaults.string(forKey: "updates.channel") == kept && launched.channel == build.channel, "\(build)")
    }
    defaults.set("stable", forKey: "updates.channel")
    featureCheck(UpdateChecker(defaults: defaults, installedVersion: "1.3.0.1", build: .canary).channel == .stable, "What was chosen stays")
    // An older app's cache, of its channel only, shows until the check it brings forward.
    let migrated = UserDefaults(suiteName: suite + ".old")!
    defer { migrated.removePersistentDomain(forName: suite + ".old") }
    let checked = Date(timeIntervalSince1970: 500_000)
    migrated.set(try! JSONEncoder().encode([release("v1.3.1", pre: false)]), forKey: "updates.releases")
    migrated.set(checked.addingTimeInterval(80_000), forKey: "updates.nextCheck")
    let old = UpdateChecker(defaults: migrated, installedVersion: "1.3.0", channel: .stable, now: { checked }, fetch: { _, done in requests += 1; completion = done })
    featureCheck(old.available?.tag_name == "v1.3.1")
    requests = 0; old.check()
    featureCheck(requests == 1, "Checked at once after the update")
    completion?(try! JSONEncoder().encode(all), HTTPURLResponse(url: URL(string: "https://api.github.com")!, statusCode: 200, httpVersion: nil, headerFields: nil), nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    featureCheck(migrated.data(forKey: "updates.releases") == nil && migrated.data(forKey: "updates.cache") != nil && old.releases.contains { $0.channel == .canary })
    print("PASS: release list endpoint, the channel's releases, prerelease taking stable releases, what the menu bar shows, the chosen channel kept")
}

func runOptionRepeatTests() {
    let ko = InputSourceIdentity(id: "ko", language: "ko"), en = InputSourceIdentity(id: "en", language: "en")
    var current = ko, clock = 0.0, posts: [CGEvent] = [], jobs: [(Double, () -> Void)] = []
    let controller = OptionInputController(environment: .init(current: { current }, english: { en }, select: { current = $0; return true },
        frontmost: { 42 }, post: { posts.append($0) }, later: { jobs.append((clock + $0, $1)) }, clock: { clock }, deadState: { _, _, _ in 0 }), marker: 998877)
    func event(_ code: CGKeyCode = 25, down: Bool = true, repeatKey: Bool = false, option: Bool = true) -> CGEvent {
        let value = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        value.flags = option ? [.maskAlternate] : []
        value.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
        return value
    }
    func handle(_ event: CGEvent) -> Bool { controller.handle(event, mode: .english, active: true) }
    func drain() {
        var turns = 0
        while !jobs.isEmpty || !posts.isEmpty {
            while !posts.isEmpty { _ = handle(posts.removeFirst()) }
            if !jobs.isEmpty { jobs.sort { $0.0 < $1.0 }; let job = jobs.removeFirst(); clock = job.0; job.1() }
            turns += 1; featureCheck(turns < 1000)
        }
    }
    _ = handle(event()); drain()
    _ = handle(event(repeatKey: true))
    _ = handle(event(0, option: false)) // ordinary text prevents merging subsequent repeats
    _ = handle(event(0, down: false, option: false))
    _ = handle(event(repeatKey: true))
    _ = handle(event(down: false))
    drain()
    featureCheck(!handle(event(option: false)))
    featureCheck(!handle(event(down: false, option: false)), "Replayed repeat must not reclaim the already-consumed physical key-up")
    // A fresh queued stroke must still consume its own release during replay.
    _ = handle(event())
    _ = handle(event(down: false))
    _ = handle(event(0, option: false))
    _ = handle(event()); _ = handle(event(down: false)); drain()
    featureCheck(!handle(event(option: false)) && !handle(event(down: false, option: false)))
    print("PASS: repeat replay after physical release, subsequent plain key-up, queued fresh stroke balance")
}

func runNativeOptionSymbolTests() {
    let ko = InputSourceIdentity(id: "ko", language: "ko"), en = InputSourceIdentity(id: "en", language: "en")
    let nativeKeys: [CGKeyCode] = [50, 65, 67, 69, 75, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92, 95]
    for (nativeKey, delivering) in nativeKeys.flatMap({ code in [false, true].map { (code, $0) } }) {
        var current = ko, clock = 0.0, jobs: [(Double, () -> Void)] = []
        var posted: [CGEvent] = [], delivered: [(Int64, CGEventType, String)] = [], transitions: [String] = []
        let controller = OptionInputController(environment: .init(current: { current }, english: { en }, select: {
            transitions.append($0.id); current = $0; return true
        }, frontmost: { 42 }, post: { posted.append($0) }, later: { jobs.append((clock + $0, $1)) }, clock: { clock },
        deadState: { _, event, _ in event.getIntegerValueField(.keyboardEventKeycode) == 50 ? 1 : 0 }), marker: 991199)
        func send(_ event: CGEvent) {
            if !controller.handle(event, mode: .english, active: true) {
                delivered.append((event.getIntegerValueField(.keyboardEventKeycode), event.type, current.id))
            }
        }
        func key(_ code: CGKeyCode, _ down: Bool = true, _ option: Bool = true, repeated: Bool = false) {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            event.flags = option ? [.maskAlternate] : []
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
            send(event)
        }
        func advance() {
            jobs.sort { $0.0 < $1.0 }; let job = jobs.removeFirst(); clock = job.0; job.1()
            while !posted.isEmpty { send(posted.removeFirst()) }
        }
        key(25); key(25, false)
        if delivering { advance() }
        key(nativeKey); key(nativeKey, repeated: true); key(nativeKey, false, false)
        key(0, true, false); key(0, false, false)
        var turns = 0
        while !jobs.isEmpty { advance(); turns += 1; featureCheck(turns < 1000) }
        featureCheck(transitions == ["en", "ko"] && !controller.busy)
        featureCheck(delivered.map { $0.0 } == [25, 25, Int64(nativeKey), Int64(nativeKey), Int64(nativeKey), 0, 0], "Queued native symbols preserve input order")
        featureCheck(delivered.map { $0.1 } == [.keyDown, .keyUp, .keyDown, .keyDown, .keyUp, .keyDown, .keyUp])
        featureCheck(delivered.map { $0.2 } == ["en", "en", "ko", "ko", "ko", "ko", "ko"], "Native symbols and keypad are never merged into English strokes")
        key(nativeKey, true, false); key(nativeKey, false, false)
        featureCheck(delivered.count == 9, "Queued repeats must not steal a subsequent plain symbol key-up")
    }
    print("PASS: native Option-won/keypad during selection/delivery, repeated symbols, ordered Hangul replay and balanced key-up")
}

func runAddedSourceTests() {
    let ko = InputSourceIdentity(id: "ko2", language: "ko"), ko3 = InputSourceIdentity(id: "ko3", language: "ko")
    let abc = InputSourceIdentity(id: "abc", language: "en"), us = InputSourceIdentity(id: "us", language: "en")
    let ja = InputSourceIdentity(id: "ja", language: "ja"), zh = InputSourceIdentity(id: "zh", language: "zh-Hans")
    let enabled = [abc, ko, ja, zh]
    func cycle(_ current: InputSourceIdentity, _ order: [String] = ["ko2", "abc", "ja"], enabled: [InputSourceIdentity] = enabled,
               history: SourceHistory = SourceHistory()) -> String? {
        cycleTarget(current: current, cycle: order, enabled: enabled, history: history)?.id
    }
    featureCheck(cycle(ko) == "abc" && cycle(abc) == "ja" && cycle(ja) == "ko2", "The Korean/English key goes round the cycle and back")
    featureCheck(cycle(ko3, enabled: enabled + [ko3]) == "abc", "Another Korean layout takes Korean's place")
    featureCheck(cycle(ko3, ["ko2", "ko3", "abc"], enabled: enabled + [ko3]) == "abc" && cycle(ko, ["ko2", "ko3", "abc"], enabled: enabled + [ko3]) == "ko3",
        "Korean sources in the cycle go by their own IDs")
    var history = SourceHistory()
    for id in ["abc", "ja", "zh"] { history.note(id) }
    featureCheck(cycle(zh, history: history) == "ja", "From outside the cycle it resumes at the most recent entry")
    featureCheck(cycle(zh) == "ko2", "or at the first one without history")
    featureCheck(cycle(ko, ["ko2", "gone", "abc"]) == "abc" && cycle(ko, enabled: [ko, ja, zh]) == "ja", "Sources gone or turned off are skipped")
    featureCheck(cycle(ko, ["ko2", "gone"]) == nil && cycle(ko, []) == nil, "Fewer than two leaves the system shortcut alone")
    let bare = InputSourceIdentity(id: "bare", language: ""), plain = InputSourceIdentity(id: "plain", language: "")
    featureCheck(cycle(bare, ["ko2", "plain", "abc"], enabled: enabled + [bare, plain], history: history) == "abc"
        && cycle(plain, ["ko2", "plain", "abc"], enabled: enabled + [bare, plain]) == "abc",
        "Sources that name no language are not taken for each other")
    var recent = SourceHistory()
    for id in ["abc", "ko2", "us", "zh"] { recent.note(id) }
    func key(_ id: String, _ current: InputSourceIdentity, returns: Bool = true, history: SourceHistory = SourceHistory()) -> String? {
        keySourceTarget(id, current: current, returns: returns, enabled: enabled + [us], history: history)?.id
    }
    featureCheck(key("zh", ko) == "zh" && key("zh", abc) == "zh" && key("zh", ja) == "zh", "A source's key goes to its source")
    featureCheck(key("ko2", abc) == "ko2" && key("abc", ko) == "abc", "Korean and English sources have keys too")
    featureCheck(key("zh", zh, history: recent) == "us" && key("ko2", ko, history: recent) == "zh", "Pressed there again, back to the source before it")
    featureCheck(key("zh", zh, returns: false, history: recent) == nil, "or nothing with that off")
    featureCheck(key("gone", ko) == nil, "A source that is gone or turned off does nothing")
    func toggle(_ current: InputSourceIdentity) -> String? { languageToggleTarget(current: current, enabled: enabled + [us], history: recent)?.id }
    featureCheck(toggle(ko) == "us" && toggle(abc) == "ko2" && toggle(zh) == "us", "Without added sources Korean and English go back and forth")
    featureCheck(movedCycle(["a", "off", "b", "c"], visible: ["a", "b", "c"], moving: "c", to: 0) == ["c", "off", "a", "b"],
        "Dragged to the top; a source turned off keeps its place")
    featureCheck(movedCycle(["a", "b", "c"], visible: ["a", "b", "c"], moving: "a", to: 3) == ["b", "c", "a"]
        && movedCycle(["a", "b", "c"], visible: ["a", "b", "c"], moving: "a", to: 1) == ["a", "b", "c"]
        && movedCycle(["a", "b", "c"], visible: ["a", "b", "c"], moving: "x", to: 0) == ["a", "b", "c"], "Dropped below itself, or not a member")
    featureCheck(sourceDisplayTitle("두벌식", provider: "구름 입력기") == "두벌식 · 구름 입력기"
        && sourceDisplayTitle("ABC", provider: nil) == "ABC" && sourceDisplayTitle("ABC", provider: "")  == "ABC"
        && sourceDisplayTitle("Gureum Han2", provider: "gureum") == "Gureum Han2", "An input method's name follows its mode's, once")
    var capped = SourceHistory()
    for index in 0..<20 { capped.note("s\(index)") }
    capped.note("s19"); capped.note("s18")
    featureCheck(capped.ids.count == 16 && capped.ids.prefix(2) == ["s18", "s19"], "History keeps the latest, once each")
    featureCheck(defaultCycle(enabled + [us]) == ["ko2", "abc", "us", "ja", "zh"], "Korean, English, then the rest as macOS lists them")
    featureCheck(sourceBadgeLabel("zh-Hans", position: 5) == "ZH" && sourceBadgeLabel("ja", position: nil) == "JA"
        && sourceBadgeLabel("fr", position: 3) == "FR" && sourceBadgeLabel("en_GB", position: 3) == "EN")
    featureCheck(sourceBadgeLabel("ain", position: 3) == "AIN" && sourceBadgeLabel("yue-Hant", position: 4) == "YUE", "Three-letter codes too")
    featureCheck(sourceBadgeLabel("", position: 3) == "3" && sourceBadgeLabel("tlh-Latn", position: 10) == "TLH" && sourceBadgeLabel("x1", position: 10) == "10",
        "Without a code of up to three letters, its place")
    featureCheck(sourceBadgeLabel("", position: 11) == "" && sourceBadgeLabel("", position: nil) == "", "Past 10, or out of the list, no number")
    featureCheck(recent.previous(of: "zh") == "us" && recent.previous(of: "ko2") == nil, "The previous source is known only from the current one")
    // Plans: a layout selected from the background while an input method is current may drop its syllable in progress.
    let layouts: Set<String> = ["abc", "us"]
    func plan(_ current: InputSourceIdentity, _ target: InputSourceIdentity, next: String?, previous: String?) -> SwitchPlan {
        switchPlan(current: current, target: target, next: next, previous: previous, isLayout: layouts.contains)
    }
    featureCheck(plan(ko, abc, next: "ja", previous: "abc") == SwitchPlan(selections: [], risky: false),
        "Korean to English whose shortcut already goes there sends the shortcut alone")
    featureCheck(plan(abc, ja, next: "ko2", previous: "ko2") == SwitchPlan(selections: ["ja", "abc"], risky: false),
        "From a layout anything can be selected first")
    featureCheck(plan(ko, ja, next: "abc", previous: "abc") == SwitchPlan(selections: ["ja", "ko2"], risky: false),
        "From Korean no layout is selected, even to set up the next one")
    featureCheck(plan(ja, ko, next: "abc", previous: "abc") == SwitchPlan(selections: ["ko2", "abc"], risky: true),
        "Into Korean the next layout is set up, at the cost of another input method's syllable")
    featureCheck(plan(ja, abc, next: "ko2", previous: "abc") == SwitchPlan(selections: [], risky: false))
    featureCheck(plan(abc, ko, next: "abc", previous: "ko2") == SwitchPlan(selections: [], risky: false), "Back to Korean from its layout is the shortcut alone")
    var interruptedHistory = SourceHistory([abc.id, ko.id, ja.id])
    interruptedHistory.invalidatePrevious()
    interruptedHistory.note(abc.id)
    featureCheck(plan(abc, ko, next: abc.id, previous: interruptedHistory.previous(of: abc.id))
        == SwitchPlan(selections: [ko.id, abc.id], risky: false),
        "After interrupted setup, establish Korean even if recency says it was previous but the native previous source is Japanese")
    featureCheck(interruptedHistory.mostRecent([ko, ja]) == ko && interruptedHistory.ids == [abc.id, ko.id, ja.id],
        "Invalidating the native previous destination preserves cycle and separate-key recency")
    interruptedHistory.note(ko.id); interruptedHistory.note(abc.id)
    interruptedHistory.preparedPrevious(); interruptedHistory.note(ko.id)
    featureCheck(interruptedHistory.previous(of: ko.id) == abc.id
        && plan(ko, abc, next: ko.id, previous: interruptedHistory.previous(of: ko.id)).selections.isEmpty,
        "A prepared switch restores a known English/Korean pair without forcing every subsequent switch through setup")
    var externalHistory = SourceHistory([abc.id, zh.id, ko.id])
    featureCheck(externalHistory.validatedPrevious(of: abc.id, system: [abc.id, ko.id, zh.id]) == ko.id
        && externalHistory.ids == [abc.id, zh.id, ko.id],
        "A missed intermediate notification does not make recency the native shortcut destination")
    featureCheck(externalHistory.validatedPrevious(of: abc.id, system: [ko.id, abc.id]) == nil
        && externalHistory.validatedPrevious(of: abc.id, system: [abc.id]) == nil,
        "A stale or incomplete system history cannot establish a previous source")
    externalHistory.invalidatePrevious()
    featureCheck(externalHistory.validatedPrevious(of: abc.id, system: [abc.id, ko.id]) == nil,
        "An interrupted switch keeps its uncertainty even when system history is available")
    var arrival = SourceArrival(target: ko.id, origin: abc.id)
    arrival.observe(abc.id, at: 1)
    arrival.observe(ko.id, at: 1.01)
    featureCheck(!arrival.settled(ko.id, at: 1.02), "A brief target observation cannot release the next switch")
    arrival.observe(abc.id, at: 1.025)
    featureCheck(arrival.sawTarget && arrival.observed != arrival.target && !arrival.settled(ko.id, at: 1.1),
        "A target that appeared then drifted away is not a completed arrival")
    featureCheck(arrival.settled(abc.id, at: 1.1), "An external selection can settle without forcing the old target back")
    arrival.observe(ko.id, at: 2)
    arrival.observe(ko.id, at: 2.01)
    featureCheck(arrival.settled(ko.id, at: 2.04) && !arrival.settled(abc.id, at: 2.04),
        "Duplicate notices do not postpone an arrival, and completion checks the source again")
    var nextFailure = NextSourceFailure()
    nextFailure.failed("F13", at: 10, attempt: 1)
    featureCheck(!nextFailure.allows("F13", at: 14) && nextFailure.allows("F16", at: 11)
        && nextFailure.allows("F13", at: 15), "A temporarily stalled shortcut is retried without resetting activation")
    nextFailure.failed("F13", at: 11, attempt: 1)
    featureCheck(nextFailure.allows("F13", at: 15), "One pulse that changed nothing and then went elsewhere fails once")
    nextFailure.failed("F13", at: 15, attempt: 2)
    featureCheck(!nextFailure.allows("F13", at: 34) && nextFailure.allows("F13", at: 35), "Failing again right after, it waits longer")
    for attempt in 3...9 { nextFailure.failed("F13", at: 100, attempt: attempt) }
    featureCheck(!nextFailure.allows("F13", at: 699) && nextFailure.allows("F13", at: 700), "but is always tried again")
    nextFailure.failed("F16", at: 700, attempt: 10)
    featureCheck(!nextFailure.allows("F16", at: 704) && nextFailure.allows("F16", at: 705), "Another F-key starts over")
    nextFailure.failed("F13", at: 20); nextFailure.clear()
    nextFailure.failed("F13", at: 30)
    featureCheck(nextFailure.allows("F13", at: 35), "An arrival in between starts over as well")
    nextFailure.clear()
    featureCheck(nextFailure.key == nil && nextFailure.allows("F13", at: 20), "A late successful arrival clears the backoff")
    let selectorDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("gksdud-selector-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: selectorDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: selectorDirectory) }
    let selector = selectorDirectory.appendingPathComponent("selector")
    func selectorScript(_ body: String) {
        try! ("#!/bin/sh\n" + body + "\n").write(to: selector, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: selector.path)
    }
    selectorScript("exit 0")
    featureCheck(selectSourcesInHelpers(["test"], executable: selector, canContinue: { true }), "A fresh selector reports its successful exit")
    selectorScript("exit 1")
    featureCheck(!selectSourcesInHelpers(["test"], executable: selector, canContinue: { true }), "A failed selector never authorizes a pulse")
    selectorScript("exec /bin/sleep 30")
    var cancellationChecks = 0
    featureCheck(!selectSourcesInHelpers(["test"], executable: selector, canContinue: { cancellationChecks += 1; return false })
        && cancellationChecks > 0, "A cancelled request stops and reaps its selector")
    let selectorStarted = ProcessInfo.processInfo.systemUptime
    featureCheck(!selectSourcesInHelpers(["test"], executable: selector, canContinue: { true })
        && ProcessInfo.processInfo.systemUptime - selectorStarted < 4, "A stuck selector is bounded rather than blocking input indefinitely")
    let spent = ProcessInfo.processInfo.systemUptime
    featureCheck(!selectSourcesInHelpers(["test"], executable: selector, until: spent, canContinue: { true })
        && ProcessInfo.processInfo.systemUptime - spent < 0.5, "A selection after the switch's time is up does not wait again")
    // Selectors start together, and each selects only when told: in order, and none after one failed or was cancelled.
    let selected = selectorDirectory.appendingPathComponent("selected")
    func selectedIDs() -> String { (try? String(contentsOf: selected, encoding: .utf8)) ?? "" }
    selectorScript("/bin/dd bs=1 count=1 >/dev/null 2>&1; [ \"$2\" = fails ] && exit 1; echo \"$2\" >> '\(selected.path)'")
    featureCheck(selectSourcesInHelpers(["a", "b", "c"], executable: selector, canContinue: { true }) && selectedIDs() == "a\nb\nc\n",
        "Selectors started together select in order")
    try? FileManager.default.removeItem(at: selected)
    featureCheck(!selectSourcesInHelpers(["a", "fails", "c"], executable: selector, canContinue: { true }) && selectedIDs() == "a\n",
        "A selector waiting behind a failed one never selects")
    try? FileManager.default.removeItem(at: selected)
    featureCheck(!selectSourcesInHelpers(["a", "b"], executable: selector, canContinue: { selectedIDs().isEmpty }) && selectedIDs() == "a\n",
        "A switch cancelled after one selection stops the selector still waiting")
    featureCheck(selectSourcesInHelpers([], executable: selector, canContinue: { true }), "No selection needs no selector")
    featureCheck(plan(ko, zh, next: "ko2", previous: "abc") == SwitchPlan(selections: ["zh", "ko2"], risky: false))
    featureCheck(plan(ko, abc, next: "ja", previous: "ja") == SwitchPlan(selections: ["abc", "ko2"], risky: true)
        && plan(ko, abc, next: nil, previous: nil).risky, "Only a lost setup leaves Korean's syllable at risk")
    featureCheck(!involvesThirdParty(["com.apple.inputmethod.Korean", "com.apple.keyboardlayout.all", nil])
        && involvesThirdParty(["com.apple.inputmethod.Korean", "com.tencent.inputmethod.wetype"]),
        "Selections have processes of their own only around a third-party input method")
    // Notifications for a source already handled.
    var notifications = SourceNotifications()
    featureCheck(notifications.handles("abc", addedSources: true) && !notifications.handles("abc", addedSources: true), "With added sources a repeat is skipped")
    featureCheck(notifications.handles("ko2", addedSources: false) && notifications.handles("ko2", addedSources: false), "Without them none is")
    featureCheck(notifications.handles("abc", addedSources: true), "Sources noted while they were off count, so turning them on skips nothing new")
    // The recent sources macOS keeps.
    let infos = [SourceInfo(id: "com.apple.keylayout.US", mode: nil, bundle: "com.apple.keyboardlayout.all", layout: true),
                 SourceInfo(id: "com.apple.inputmethod.Korean.2SetKorean", mode: "com.apple.inputmethod.Korean.2SetKorean", bundle: "com.apple.inputmethod.Korean", layout: false),
                 SourceInfo(id: "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", mode: "com.apple.inputmethod.Japanese", bundle: "com.apple.inputmethod.Kotoeri.RomajiTyping", layout: false),
                 SourceInfo(id: "com.apple.keylayout.ABC-AZERTY", mode: nil, bundle: "com.apple.keyboardlayout.all", layout: true)]
    let entries: [[String: Any]] = [["Bundle ID": "com.apple.inputmethod.Korean", "Input Mode": "com.apple.inputmethod.Korean.2SetKorean"],
                                    ["KeyboardLayout ID": 0, "KeyboardLayout Name": "U.S."],
                                    ["Bundle ID": "com.apple.inputmethod.Kotoeri.RomajiTyping", "Input Mode": "com.apple.inputmethod.Japanese"],
                                    ["KeyboardLayout Name": "ABC – AZERTY"], ["KeyboardLayout Name": "Removed"], ["KeyboardLayout Name": "U.S."]]
    featureCheck(systemHistory(entries, sources: infos) == ["com.apple.inputmethod.Korean.2SetKorean", "com.apple.keylayout.US",
        "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", "com.apple.keylayout.ABC-AZERTY"], "Entries map to sources until one does not")
    // The earlier cycle-or-separate choice: separate kept Korean and English on the Korean/English key, and its source's key.
    let migrateSuite = "io.gksdud.added-migrate-tests.\(UUID().uuidString)", migrateDefaults = UserDefaults(suiteName: migrateSuite)!
    defer { migrateDefaults.removePersistentDomain(forName: migrateSuite) }
    let migrating = Engine(defaults: migrateDefaults, discover: { [] })
    migrating.accessibilityTrusted = { true }
    featureCheck(!migrating.sourceKeyReturns, "Going back with a source's key is off until chosen")
    migrateDefaults.set(1, forKey: "addedSourceMode"); migrateDefaults.set("zh", forKey: "separateSource")
    migrateDefaults.set(NSNumber(value: spaceCombos[2]), forKey: "separateKey")
    migrating.migrateAddedSources(enabled: enabled + [us], history: SourceHistory(["zh", "us", "ko2"]))
    featureCheck(migrating.cycleSources == ["ko2", "us"] && migrating.sourceKeys == ["zh": spaceCombos[2]] && migrating.sourceKeyReturns
        && ["addedSourceMode", "separateSource", "separateKey"].allSatisfy { migrateDefaults.object(forKey: $0) == nil }, "Separate becomes a cycle of the most recent Korean and English, and a key")
    migrateDefaults.removeObject(forKey: "sourceKeyReturns")
    migrateDefaults.set(0, forKey: "addedSourceMode"); migrateDefaults.set("ja", forKey: "separateSource")
    migrating.migrateAddedSources(enabled: enabled)
    featureCheck(migrating.cycleSources == ["ko2", "us"] && migrating.sourceKeys == ["zh": spaceCombos[2]]
        && migrateDefaults.object(forKey: "separateSource") == nil && !migrating.sourceKeyReturns,
        "Cycling keeps its cycle and drops the unused separate settings; going back stays off")
    migrating.migrateAddedSources(enabled: [])
    featureCheck(migrating.cycleSources == ["ko2", "us"], "Once only")
    migrating.setSourceKey(spaceCombos[2], for: "ja")
    featureCheck(migrating.sourceKeys == ["ja": spaceCombos[2]], "One source per key")
    migrating.setSourceKey(sources[1], for: "ja"); migrating.setSourceKey(sources[3], for: "abc")
    featureCheck(migrating.sourceKeys == ["ja": sources[1], "abc": sources[3]] && migrating.usedSourceKeys.isEmpty, "Unused while added sources are off")
    migrateDefaults.set(true, forKey: "addedSources"); migrating.disabledSources = ["abc"]
    featureCheck(migrating.usedSourceKeys == ["ja": sources[1]] && migrating.sourceKeyTargets.mapValues(\.name) == [sources[1]: "F18"],
        "A source turned off leaves its key unused")
    migrating.disabledSources = []
    featureCheck(migrating.sourceKeyTargets.mapValues(\.name) == [sources[1]: "F18", sources[3]: "F17"] && migrating.sourceKeyMappings.count == 2,
        "Each single key on an F-key of its own")
    print("PASS: added input sources: cycle order, other layouts, exact IDs, outside the cycle, missing and turned-off sources, sources' keys and back, history, badges, switch plans, landing, notifications, system history, earlier settings")
}
// Drives the running gksdud with its switch keys, then reads the input source and what this probe's text view receives.
// Launch the test app from build.sh, signed like the installed one, so it has gksdud's Accessibility permission:
// open -n -W --stdout <file> <test app> --args --probe-input-sources
// Needs Korean, English and one more input source. It turns added sources, long press and case preservation on in the
// running app's settings, which this probe shares, and puts them back afterwards. Letters go only to this probe; switch keys
// go only while it is frontmost.
func probeInputSources() throws {
    func failure(_ code: Int, _ message: String) -> NSError { NSError(domain: "probe", code: code, userInfo: [NSLocalizedDescriptionKey: message]) }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular); app.finishLaunching()
    guard AXIsProcessTrusted() else { throw failure(1, "Launch the gksdud bundle with open -n so the probe has its accessibility permission.") }
    let saved = UserDefaults.standard
    let target = switchTargets.first { $0.name == saved.string(forKey: "target") } ?? targets[6]
    guard NSRunningApplication.runningApplications(withBundleIdentifier: UpdateValidation.identifier).contains(where: { $0.processIdentifier != getpid() }),
          saved.object(forKey: "active") == nil || saved.bool(forKey: "active") else { throw failure(2, "Run gksdud with activation on first.") }
    let suite = "io.gksdud.sources-probe.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let delegate = AppDelegate(engine: Engine(defaults: defaults, discover: { [] }))
    let enabled = delegate.enabledSources()
    guard let ko = enabled.first(where: isKorean), let en = enabled.first(where: isEnglish),
          let foreign = enabled.first(where: { !isKorean($0) && !isEnglish($0) }),
          let korean = AppDelegate.sourceForID(ko.id), let english = AppDelegate.sourceForID(en.id),
          let other = AppDelegate.sourceForID(foreign.id) else {
        defaults.removePersistentDomain(forName: suite); throw failure(3, "Korean, English and one more input source are required.")
    }
    let keys = ["addedSources", "cycleSources", "sourceKeys", "disabledSources", "sourceKeyReturns", "longPressCapsLock", "preserveCapsLock"]
    let backup = keys.map { saved.object(forKey: $0) }
    let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 140), styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = "gksdud 입력 소스 추가 실험"
    let text = NSTextView(frame: NSRect(x: 10, y: 10, width: 500, height: 120)); text.font = .systemFont(ofSize: 24)
    panel.contentView!.addSubview(text); panel.center()
    let previousApp = NSWorkspace.shared.frontmostApplication
    let savedSource = TISCopyCurrentKeyboardInputSource()!.takeRetainedValue()
    func pump(_ duration: TimeInterval) {
        let end = Date(timeIntervalSinceNow: duration)
        while Date() < end {
            if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true) { app.sendEvent(event) }
        }
    }
    let savedCaps = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
    defer {
        for (key, value) in zip(keys, backup) { saved.set(value, forKey: key) }
        try? setCapsLock(savedCaps)
        text.inputContext?.discardMarkedText(); _ = TISSelectInputSource(savedSource); pump(0.3)
        panel.orderOut(nil); previousApp?.activate(options: [])
        defaults.removePersistentDomain(forName: suite)
    }
    // Right after this app launches, a switch after the sources are reordered can miss it, so it waits a little.
    panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(text); app.activate(ignoringOtherApps: true); pump(5)
    func frontmost() -> Bool { panel.isKeyWindow && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() }
    func focus() throws {
        guard !frontmost() else { return }
        panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(text); app.activate(ignoringOtherApps: true); pump(0.3)
        guard frontmost() else {
            throw failure(4, "The probe window lost focus to \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"); no more keys were sent.")
        }
    }
    // Through the HID stream, so the running gksdud's tap and the system shortcut see it.
    func press(_ code: Int, _ flags: CGEventFlags = []) throws {
        try focus()
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
            // Added, not replaced: an F-key keeps the function flag its shortcut is saved with.
            event.flags.insert(flags); event.post(tap: .cghidEventTap)
        }
        pump(0.6)
    }
    func type(_ codes: [Int]) throws {
        try focus()
        for code in codes { for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!.postToPid(getpid()) }; pump(0.06) }
        pump(0.2)
    }
    // Held past the long press.
    func hold(_ code: Int) throws {
        try focus()
        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true)!.post(tap: .cghidEventTap); pump(0.8)
        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false)!.post(tap: .cghidEventTap); pump(0.6)
    }
    // This app's own selection reaches its input, unlike one from the background.
    func start(_ source: TISInputSource) throws {
        try focus(); text.inputContext?.discardMarkedText(); text.string = ""
        _ = TISSelectInputSource(source == english ? korean : english); pump(0.3)
        _ = TISSelectInputSource(source); pump(0.5)
    }
    var caps: Bool { CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift) }
    var passed = 0, total = 0
    func expect(_ name: String, _ source: InputSourceIdentity, _ typed: (String) -> Bool) {
        let current = delegate.currentSource?.id ?? "", ok = current == source.id && typed(text.string)
        total += 1; if ok { passed += 1 }
        print("PROBE \(ok ? "PASS" : "FAIL"): \(name), expected=\(source.id), actual=\(current) text=\(text.string.debugDescription)")
    }
    // Typing in the added source gives neither plain letters nor Hangul; pinyin's letters are still being composed.
    func foreignText(_ typed: String) -> Bool {
        (!typed.hasSuffix("ka") || text.hasMarkedText()) && !typed.unicodeScalars.contains { (0x3131...0xD7A3).contains($0.value) }
    }
    let (g, k, a) = (kVK_ANSI_G, kVK_ANSI_K, kVK_ANSI_A), space = kVK_Space
    saved.set(true, forKey: "addedSources"); saved.set(false, forKey: "longPressCapsLock"); saved.set(false, forKey: "preserveCapsLock")
    for key in ["sourceKeys", "disabledSources"] { saved.removeObject(forKey: key) }
    saved.set(true, forKey: "sourceKeyReturns")
    saved.set([ko.id, en.id, foreign.id], forKey: "cycleSources"); pump(1.2)
    try start(korean); try type([g])
    try press(target.keyCode); try type([k, a])
    expect("cycle: Korean composing -> English", en) { $0 == "ㅎka" }
    text.string = ""; try press(target.keyCode); try type([k, a])
    expect("cycle: English -> \(foreign.id)", foreign, foreignText)
    text.inputContext?.discardMarkedText(); text.string = ""
    try press(target.keyCode); try type([g, k])
    expect("cycle: \(foreign.id) -> Korean", ko) { $0 == "하" }
    try type([g]); try press(target.keyCode); try type([k, a])
    // The next syllable takes ㅎ as its final consonant, and it still goes along.
    expect("cycle: second round, Korean composing -> English", en) { $0 == "핳ka" }
    // Korean and English on the Korean/English key, and the other source on a key of its own.
    saved.set([ko.id, en.id], forKey: "cycleSources"); saved.set([foreign.id: NSNumber(value: spaceCombos[2])], forKey: "sourceKeys"); pump(1.2)
    try start(korean)
    try press(space, .maskAlternate); try type([k, a])
    expect("key: Korean -> \(foreign.id)", foreign, foreignText)
    text.inputContext?.discardMarkedText(); text.string = ""
    try press(space, .maskAlternate); try type([g, k])
    expect("key: back to Korean", ko) { $0 == "하" }
    // The way back set English up as the shortcut's previous source, so Korean's syllable in progress goes along.
    text.string = ""; try type([g]); try press(target.keyCode); try type([k, a])
    expect("key: Korean composing -> English after it", en) { $0 == "ㅎka" }
    text.string = ""; try press(space, .maskAlternate); try press(space, .maskAlternate); try type([k, a])
    expect("key: there and back to English", en) { $0 == "ka" }
    // Pressed again before each switch lands: twice comes back, three times goes.
    func quick(_ times: Int) throws {
        try focus()
        for _ in 0..<times {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(space), keyDown: down)!
                event.flags.insert(.maskAlternate); event.post(tap: .cghidEventTap)
            }
            pump(0.04)
        }
        pump(0.8)
    }
    try start(korean); try quick(2); try type([g, k])
    expect("key: twice quickly comes back", ko) { $0 == "하" }
    text.string = ""; try quick(3); try type([k, a])
    expect("key: three times quickly goes", foreign, foreignText)
    saved.set(false, forKey: "sourceKeyReturns"); pump(0.3)
    text.inputContext?.discardMarkedText(); text.string = ""; try press(space, .maskAlternate); try type([k, a])
    expect("key: pressed again with going back off stays", foreign, foreignText)
    saved.set(true, forKey: "sourceKeyReturns")
    // A Korean source's key goes there from anywhere, and back.
    saved.set([ko.id: NSNumber(value: spaceCombos[2])], forKey: "sourceKeys"); saved.set([en.id, foreign.id], forKey: "cycleSources"); pump(1.2)
    try start(english); try press(space, .maskAlternate); try type([g, k])
    expect("Korean's key: English -> Korean", ko) { $0 == "하" }
    text.string = ""; try press(target.keyCode); try type([k, a])
    expect("Korean outside the cycle: back to it at English", en) { $0 == "ka" }
    text.string = ""; try press(target.keyCode); try press(space, .maskAlternate); try type([g, k])
    expect("Korean's key: \(foreign.id) -> Korean", ko) { $0 == "하" }
    // Long press ends in English upper- or lowercase from any source, and case preservation keeps English's case past others.
    saved.set([ko.id, en.id, foreign.id], forKey: "cycleSources"); saved.removeObject(forKey: "sourceKeys")
    saved.set(true, forKey: "longPressCapsLock"); saved.set(true, forKey: "preserveCapsLock"); pump(1.2)
    try? setCapsLock(false); pump(0.2)
    try start(other); text.string = ""; try hold(target.keyCode); try type([k, a])
    expect("long press: \(foreign.id) -> English", en) { $0 == (caps ? "KA" : "ka") }
    // From English the press goes round and the hold comes back.
    if !caps { text.string = ""; try hold(target.keyCode); try type([k, a]) }
    expect("long press: English uppercase", en) { $0 == "KA" && caps }
    text.string = ""; try press(target.keyCode); try type([k, a])
    expect("preserved: English uppercase -> \(foreign.id) types its own", foreign) { foreignText($0) && !caps }
    text.inputContext?.discardMarkedText(); text.string = ""; try press(target.keyCode); try type([g, k])
    expect("preserved: -> Korean", ko) { $0 == "하" && !caps }
    text.string = ""; try press(target.keyCode); try type([k, a])
    expect("preserved: back in English uppercase", en) { $0 == "KA" && caps }
    // Into Korean with the Korean/English key, as typing would.
    text.string = ""; try press(target.keyCode); try press(target.keyCode); try hold(target.keyCode); try type([k, a])
    expect("long press: Korean -> English lowercase", en) { $0 == "ka" && !caps }
    print("PROBE RESULT: \(passed)/\(total) added input source cases")
    guard passed == total else { throw failure(7, "Added input source expectations failed.") }
}

func runUniversalControlTests() {
    featureCheck(remoteLongPress(down: 10, tapDown: nil), "A press the tap never saw is remote")
    featureCheck(!remoteLongPress(down: 10, tapDown: 10.05), "The tap seeing the press after the device keeps it local")
    featureCheck(!remoteLongPress(down: 10, tapDown: 9.95), "The tap seeing the press before the device keeps it local")
    featureCheck(remoteLongPress(down: 10, tapDown: 5), "An older tap press does not claim this one")
    var keyboards = RemoteKeyboards(), lookups: [UInt64] = []
    keyboards.inKernel = { lookups.append($0); return $0 < 1 << 40 }
    let key = CGEvent(keyboardEventSource: nil, virtualKey: 64, keyDown: true)!
    featureCheck(!keyboards.sentFromOtherMac(key) && lookups.isEmpty, "An event with no sending service is this Mac's")
    key.setIntegerValueField(RemoteKeyboards.senderField!, value: 34407378380128265)
    featureCheck(keyboards.sentFromOtherMac(key) && keyboards.sentFromOtherMac(key) && lookups == [34407378380128265],
                 "A service outside the kernel is another Mac's, looked up once")
    key.setIntegerValueField(RemoteKeyboards.senderField!, value: 4294969256)
    featureCheck(!keyboards.sentFromOtherMac(key), "Posted events and this Mac's keyboards are local")
    featureCheck(HIDKeyboardDevice.local(4294969256, kernel: [4294969256]) && !HIDKeyboardDevice.local(34407378380128265, kernel: [4294969256])
                 && !HIDKeyboardDevice.local(nil, kernel: []), "Another Mac's keyboards are not listed for mapping")
    featureCheck(HIDKeyboardDevice.local(34407378380128265, kernel: nil), "Without the kernel's list, every keyboard stays")
    // Compatibility mode: decided at the press, so repeats and the release follow it; a long hold does not switch.
    var gate = NativeRemoteGate(), asked = 0
    func ask(_ answer: Bool) -> () -> Bool { { asked += 1; return answer } }
    featureCheck(gate.handle(code: 80, down: true, repeatKey: false, now: 1, claims: ask(false)) == (false, false)
                 && gate.handle(code: 80, down: true, repeatKey: true, now: 1.1, claims: ask(true)) == (false, false)
                 && gate.handle(code: 80, down: false, repeatKey: false, now: 1.2, claims: ask(true)) == (false, false) && asked == 1,
                 "An unclaimed press keeps its repeats and release")
    featureCheck(gate.handle(code: 80, down: true, repeatKey: false, now: 2, claims: ask(true)) == (true, false)
                 && gate.handle(code: 80, down: true, repeatKey: true, now: 2.1, claims: ask(false)) == (true, false)
                 && gate.handle(code: 80, down: false, repeatKey: false, now: 2.2, claims: ask(false)) == (true, true) && asked == 2,
                 "A claimed press passes with its repeats and release, which switches")
    _ = gate.handle(code: 80, down: true, repeatKey: false, now: 3, claims: ask(true))
    featureCheck(gate.handle(code: 80, down: false, repeatKey: false, now: 3.5, claims: ask(true)) == (true, false), "A long hold does not switch")
    _ = gate.handle(code: 80, down: true, repeatKey: false, now: 4, claims: ask(true))
    featureCheck(gate.handle(code: 80, down: true, repeatKey: false, now: 5, claims: ask(false)) == (false, false) && gate.held.isEmpty,
                 "A new press after a missed release decides again")
    let suite = "io.gksdud.universal-control-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "escapeToEnglish")
    let engine = Engine(defaults: defaults, discover: { [] })
    let delegate = AppDelegate(engine: engine)
    delegate.remoteKeyboards.inKernel = { $0 < 1 << 40 }
    let code = Int64(engine.target.keyCode)
    let remote = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true)!
    remote.setIntegerValueField(RemoteKeyboards.senderField!, value: 34407378380128265)
    let local = remote.copy()!; local.setIntegerValueField(RemoteKeyboards.senderField!, value: 4294969256)
    featureCheck(!delegate.passesNatively(remote, code: code, down: true, repeated: false), "Off by default")
    defaults.set(true, forKey: "universalControlCompat")
    featureCheck(!delegate.passesNatively(local, code: code, down: true, repeated: false), "This Mac's keys keep the press switch")
    featureCheck(!delegate.passesNatively(remote, code: 0, down: true, repeated: false), "Other keys from there are left alone")
    engine.paused = true
    featureCheck(!delegate.passesNatively(remote, code: code, down: true, repeated: false), "Paused, nothing is claimed")
    engine.paused = false
    featureCheck(delegate.passesNatively(remote, code: code, down: true, repeated: false) && delegate.sentSwitch == nil,
                 "The other Mac's press goes on as it came, not switching yet")
    defaults.set(false, forKey: "universalControlCompat")
    featureCheck(delegate.passesNatively(remote, code: code, down: false, repeated: false) && delegate.sentSwitch != nil,
                 "Its release follows even after turning it off, and ESC hears of the switch")
    // The other Mac's key-up right after a long press here, still in the switching window, is not learned from; the next
    // press from there sets the case straight whatever the lock here did meanwhile.
    for upper in [false, true] {
        var caps = EnglishCapsState()
        caps.enable(actual: upper)
        caps.willSwitch(english: true, actual: upper, longPress: true)
        caps.committedLongPress(!upper)
        caps.lockSeen(english: true, actual: upper)
        featureCheck(caps.remembered == !upper, "A lock seen mid-switch is not remembered")
        caps.switching = false
        caps.followSender(upper)
        featureCheck(caps.beforeLongPress(actual: !upper, preserving: true) == upper, "A long press toggles from the sending keyboard's lock")
    }
    print("PASS: Universal Control long press told from the tap's, other Mac's keys by sending service, its lock followed, compatibility mode")
}

func runSourceSwitchTests() {
    let name = "io.gksdud.source-switch-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let delegate = AppDelegate(engine: Engine(defaults: defaults, discover: { [] }))
    // Not the app that happens to be in front while the tests run.
    delegate.frontmostPID = { 100 }
    delegate.switchLanding = "com.example.Target"; delegate.sourceSwitchOwner = -1
    delegate.nextSent = ("from", "to", "F19")
    let oldGeneration = delegate.landingGeneration
    delegate.cancelSourceSwitch()
    featureCheck(delegate.switchLanding == nil && delegate.sourceSwitchOwner == nil && delegate.nextSent == nil
        && delegate.queuedSwitch == nil && !delegate.holdKeys && delegate.landingGeneration > oldGeneration,
        "Focus loss invalidates delayed corrections and releases switch state")
    delegate.switchLanding = "com.example.Target"
    delegate.sourceSwitchOwner = 100
    delegate.queuedSwitch = (InputSourceIdentity(id: "com.example.Queued", language: "en"), (CGEvent(source: nil)!, CGEvent(source: nil)!))
    delegate.sourceMouseDown()
    featureCheck(delegate.switchLanding == nil && delegate.queuedSwitch == nil && delegate.sourceSwitchOwner == nil,
        "A mouse interaction cancels corrections and queued requests before a manual menu selection")
    let rejectedGeneration = delegate.landingGeneration
    featureCheck(!delegate.switchSource(to: InputSourceIdentity(id: "com.example.Target", language: "en"),
        from: InputSourceIdentity(id: "com.example.Origin", language: "ko"), pulse: (CGEvent(source: nil)!, CGEvent(source: nil)!), owner: -1)
        && delegate.sourceSwitchOwner == nil && delegate.landingGeneration == rejectedGeneration,
        "A stale app owner is rejected before adopting a new front app or preparing any source")
    var posted: [CGEvent] = []
    delegate.postHeldKey = { posted.append($0) }
    func key(_ down: Bool, repeated: Bool = false) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 5, keyDown: down)!
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
        return event
    }
    delegate.switchLanding = "target"
    delegate.sourceSwitchOwner = 100
    delegate.holdKeys = true; delegate.heldKeys = [key(true)]
    delegate.sourceMouseDown()
    featureCheck(posted.isEmpty && delegate.heldKeys.isEmpty && !delegate.holdKeys,
        "Clicking another field in the same app discards buffered text instead of posting it under the click")
    featureCheck(delegate.sourceDiscardedKeys.consumes(key(true, repeated: true))
        && delegate.sourceDiscardedKeys.consumes(key(false)) && !delegate.sourceDiscardedKeys.consumes(key(true)),
        "Discarded presses keep their repeats and release out of the new field, without swallowing a new press")
    delegate.sourceDiscardedKeys.discard([key(true)])
    featureCheck(!delegate.sourceDiscardedKeys.consumes(key(true)), "A fresh press recovers when the old release was lost")
    delegate.sourceDiscardedKeys.discard([key(true), key(false)])
    featureCheck(!delegate.sourceDiscardedKeys.consumes(key(false)), "A fully discarded pair does not claim an unrelated release")
    featureCheck(!delegate.holdKey(key(false)) && delegate.heldKeys.isEmpty,
        "A release whose press already reached the app is never captured and discarded")
    featureCheck(!delegate.holdKey(key(true, repeated: true)) && !delegate.holdKey(key(false)) && delegate.heldKeys.isEmpty,
        "Repeating an already delivered press cannot transfer ownership of its release into the buffer")
    featureCheck(delegate.holdKey(key(true)) && delegate.holdKey(key(false)) && delegate.bufferedSourceKeys.isEmpty,
        "Only a buffered press claims its release")
    delegate.discardHeldKeys()
    for external in ["origin", "foreign"] {
        let beforeInterrupt = posted.count
        delegate.switchLanding = "target"
        delegate.sourceSwitchOwner = 100
        delegate.sourceHistory = SourceHistory(["origin", "target"])
        delegate.sourceArrival = SourceArrival(target: "target", origin: "origin")
        delegate.sourceArrival?.observe("target", at: 1)
        delegate.sourceArrival?.observe(external, at: 1.01)
        delegate.queuedSwitch = (InputSourceIdentity(id: "queued", language: "en"), (CGEvent(source: nil)!, CGEvent(source: nil)!))
        delegate.holdKeys = true; delegate.heldKeys = [key(true), key(false)]
        delegate.nextSent = ("origin", "target", "F13"); delegate.engine.nextFailure.failed("F13", at: 1)
        delegate.settleSourceArrival(external, at: 1.1)
        featureCheck(delegate.engine.nextFailure.allows("F13", at: 1.2), "The next-source shortcut that reached its target is not held back by a later choice")
        featureCheck(delegate.switchLanding == nil && delegate.sourceArrival == nil && delegate.queuedSwitch == nil
            && delegate.sourceSwitchOwner == nil && delegate.heldKeys.isEmpty && !delegate.holdKeys && posted.count == beforeInterrupt + 2
            && delegate.sourceHistory.previous(of: "origin") == nil && delegate.logicalSource == delegate.currentSource,
            "An external choice cancels the old goal and queue but preserves same-field text; the next key starts from the actual source")
    }
    let afterInterrupts = posted.count
    delegate.sourceSwitchOwner = 100
    delegate.switchLanding = "target"
    delegate.sourceArrival = SourceArrival(target: "target", origin: "origin")
    delegate.sourceArrival?.observe("origin", at: 1)
    delegate.settleSourceArrival("origin", at: 1.1)
    featureCheck(delegate.switchLanding == "target" && posted.count == afterInterrupts, "An unchanged origin waits without sending another pulse")
    delegate.sourceArrival?.observe("foreign", at: 1.2)
    delegate.nextSent = ("origin", "target", "F13")
    delegate.settleSourceArrival("foreign", at: 1.3)
    featureCheck(delegate.switchLanding == nil && posted.count == afterInterrupts, "A third source is preserved even when the target was never seen")
    featureCheck(!delegate.engine.nextFailure.allows("F13", at: 6.2) && delegate.engine.nextFailure.allows("F13", at: 6.3),
        "The next-source shortcut that went elsewhere is left alone for a while")
    delegate.engine.nextFailure.clear()
    delegate.sourceSwitchOwner = 100
    delegate.switchLanding = "target"
    delegate.sourceArrival = SourceArrival(target: "target", origin: "origin")
    delegate.sourceArrival?.observe("target", at: 2)
    delegate.holdKeys = true; delegate.heldKeys = [key(true), key(false)]
    delegate.settleSourceArrival("target", at: 2.1)
    featureCheck(delegate.switchLanding == nil && !delegate.holdKeys && posted.count == afterInterrupts + 2,
        "A stable intended arrival still releases its buffered press and release in order")
    delegate.sourceSwitchOwner = 100
    delegate.switchLanding = "target"
    delegate.holdKeys = true; delegate.heldKeys = [key(true), key(false)]
    let timeoutGeneration = delegate.landingGeneration
    delegate.expireSourceSwitch(generation: timeoutGeneration - 1, owner: delegate.sourceSwitchOwner)
    featureCheck(delegate.switchLanding == "target" && posted.count == afterInterrupts + 2, "A stale timeout cannot finish another request")
    delegate.expireSourceSwitch(generation: timeoutGeneration, owner: delegate.sourceSwitchOwner)
    featureCheck(delegate.switchLanding == nil && !delegate.holdKeys && posted.count == afterInterrupts + 4,
        "A timeout in the same input window releases normal text without forcing an input source")
    var waiting = SourceArrival(target: "target", origin: "origin", started: 10)
    featureCheck(!waiting.stalled(at: 10.29) && waiting.stalled(at: 10.3), "A switch that changed nothing is given a moment before it counts as unheard")
    waiting.observe("origin", at: 10.1)
    featureCheck(waiting.stalled(at: 10.3), "A notice that leaves the source where it started is still nothing")
    waiting.observe("target", at: 10.2); waiting.observe("origin", at: 10.25)
    featureCheck(!waiting.stalled(at: 10.5), "A switch that reached its target and was undone is not retried")
    var elsewhere = SourceArrival(target: "target", origin: "origin", started: 10)
    elsewhere.observe("foreign", at: 10.1)
    featureCheck(!elsewhere.stalled(at: 10.5), "A switch that went elsewhere is settled as one, not retried")
    func stall() {
        delegate.sourceSwitchOwner = 100
        delegate.switchLanding = "target"
        delegate.sourceHistory = SourceHistory(["origin", "target"])
        delegate.sourceArrival = SourceArrival(target: "target", origin: "origin", started: 10)
        delegate.queuedSwitch = (InputSourceIdentity(id: "queued", language: "en"), (CGEvent(source: nil)!, CGEvent(source: nil)!))
        delegate.nextSent = ("origin", "target", "F13")
        delegate.holdKeys = true; delegate.heldKeys = [key(true), key(false)]
    }
    let beforeStall = posted.count
    delegate.engine.nextFailure.clear()
    var answers = true
    delegate.keyFocusAnswers = { answers }
    stall()
    delegate.retryStalledSwitch(at: 10.2)
    featureCheck(delegate.switchLanding == "target" && delegate.queuedSwitch != nil && posted.count == beforeStall,
        "A key right after a switch still waits behind it")
    answers = false
    delegate.retryStalledSwitch(at: 10.6)
    featureCheck(delegate.switchLanding == "target" && delegate.queuedSwitch != nil && delegate.engine.nextFailure.allows("F13", at: 10.7),
        "A busy app keeps the first shortcut to go through: nothing is sent on top of it")
    answers = true
    delegate.frontmostPID = { 7 }
    delegate.retryStalledSwitch(at: 10.6)
    featureCheck(delegate.switchLanding == "target", "Another app's unheard switch is left to its own cancellation")
    delegate.frontmostPID = { 100 }
    delegate.retryStalledSwitch(at: 10.6)
    featureCheck(delegate.switchLanding == nil && delegate.sourceArrival == nil && delegate.queuedSwitch == nil && !delegate.holdKeys
        && posted.count == beforeStall + 2 && delegate.sourceHistory.previous(of: "origin") == nil
        && delegate.logicalSource == delegate.currentSource && !delegate.engine.nextFailure.allows("F13", at: 10.7),
        "A key pressed after an unheard switch gives it up and starts from the source in use, by selections")
    delegate.engine.nextFailure.clear()
    // The process macOS switches to the previous source with, ended and started again.
    var up = true, there = true, starts = 0, clock: TimeInterval = 100, upAt: TimeInterval?
    var switcher = InputSwitcher()
    switcher.running = { up }; switcher.present = { there }; switcher.start = { starts += 1 }
    switcher.now = { clock }
    switcher.pause = { clock += $0; if let at = upAt, clock >= at { up = true } }
    switcher.wake(waiting: true)
    featureCheck(starts == 0 && clock == 100, "A running input switcher is left alone and nothing waits")
    up = false; there = false
    switcher.wake(waiting: true)
    featureCheck(starts == 0 && clock == 100, "Without the switcher's launch agent nothing is started or waited for")
    there = true; upAt = 100.1
    switcher.wake(waiting: true)
    featureCheck(starts == 1 && up && clock >= 100.1 && clock < 100.12 && !switcher.pending, "A pulse starts an ended switcher and waits until it is up")
    up = false; upAt = 200.1; clock = 200
    switcher.wake(waiting: false)
    featureCheck(starts == 2 && clock == 200, "Found gone between presses, it is started without waiting")
    clock = 200.05
    switcher.wake(waiting: true)
    featureCheck(starts == 2 && up && clock >= 200.1 && clock < 200.12, "A pulse right after that start waits for it instead of starting another")
    up = false; upAt = nil; clock = 300
    switcher.wake(waiting: true)
    featureCheck(starts == 3 && !up && clock >= 300.3 && clock < 300.32, "One that does not come up is waited for only so long")
    clock = 301
    switcher.wake(waiting: true); switcher.wake(waiting: false)
    featureCheck(starts == 3 && clock == 301, "And is then left alone for a while: no press waits again, nothing is started again")
    clock = 311
    switcher.wake(waiting: false)
    featureCheck(starts == 4 && switcher.gap == 40, "Later it is tried again")
    clock = 330
    switcher.wake(waiting: false); switcher.wake(waiting: true)
    featureCheck(starts == 4 && clock == 330, "Each time it does not come up, the next try is further away")
    clock = 352
    switcher.wake(waiting: false)
    up = true; switcher.wake(waiting: false)
    featureCheck(starts == 5 && !switcher.pending, "Up at last, that start is over")
    up = false; clock = 360
    switcher.wake(waiting: false)
    let short = switcher.gap
    clock = 380
    switcher.wake(waiting: false)
    featureCheck(starts == 5 && short == 600 && switcher.gap == 600, "Ended soon after its start, it is not started again at once, and that is counted once")
    upAt = 380.05
    switcher.wake(waiting: true)
    featureCheck(starts == 6 && up && clock < 380.07, "A pulse still starts it then")
    up = false; clock = 500
    switcher.wake(waiting: false)
    featureCheck(starts == 7 && switcher.gap == InputSwitcher.rest, "One that ran for a while is started again at once")
    print("PASS: source switch ownership, same-app click buffer disposal, discarded releases, external choices, queued cancellation, unheard switches and the ended input switcher")
}

func runTelegramEnterTests() {
    featureCheck(TelegramEnterFix.applies(bundleIdentifier: "ru.keepcoder.Telegram", settingEnabled: true))
    featureCheck(!TelegramEnterFix.applies(bundleIdentifier: "ru.keepcoder.Telegram", settingEnabled: false))
    featureCheck(!TelegramEnterFix.applies(bundleIdentifier: "com.apple.TextEdit", settingEnabled: true))
    featureCheck(!TelegramEnterFix.applies(bundleIdentifier: nil, settingEnabled: true))

    featureCheck(TelegramEnterFix.startsPulse(type: .keyDown, code: Int64(kVK_Return), flags: [], repeated: false, composing: true))
    featureCheck(TelegramEnterFix.startsPulse(type: .keyDown, code: Int64(kVK_ANSI_KeypadEnter), flags: [], repeated: false, composing: true))
    featureCheck(!TelegramEnterFix.startsPulse(type: .keyDown, code: Int64(kVK_Return), flags: .maskShift, repeated: false, composing: true),
        "Shift+Enter stays a newline")
    featureCheck(!TelegramEnterFix.startsPulse(type: .keyDown, code: Int64(kVK_Return), flags: .maskCommand, repeated: false, composing: true))
    featureCheck(!TelegramEnterFix.startsPulse(type: .keyDown, code: Int64(kVK_Return), flags: [], repeated: true, composing: true))
    featureCheck(!TelegramEnterFix.startsPulse(type: .keyUp, code: Int64(kVK_Return), flags: [], repeated: false, composing: true))
    featureCheck(!TelegramEnterFix.startsPulse(type: .keyDown, code: Int64(kVK_Return), flags: [], repeated: false, composing: false))
    featureCheck(!TelegramEnterFix.startsPulse(type: .keyDown, code: Int64(kVK_Space), flags: [], repeated: false, composing: true))

    var tracker = HangulCompositionTracker()
    func stroke(_ code: Int64, korean: Bool = true, flags: CGEventFlags = [], type: CGEventType = .keyDown) -> Bool {
        tracker.note(type: type, code: code, flags: flags, korean: korean)
    }
    featureCheck(!stroke(Int64(kVK_Return)))
    featureCheck(stroke(Int64(kVK_ANSI_R)) && tracker.composing)
    featureCheck(stroke(Int64(kVK_ANSI_K), flags: .maskShift), "Shift letters keep the composition")
    featureCheck(!stroke(Int64(kVK_Space)), "Space ends it")
    featureCheck(stroke(Int64(kVK_ANSI_R)))
    featureCheck(stroke(Int64(kVK_Delete)), "Backspace may leave a shorter composition")
    featureCheck(stroke(Int64(kVK_ForwardDelete)), "Forward delete may leave one too")
    featureCheck(!stroke(Int64(kVK_Delete), flags: .maskCommand), "Command+Backspace ends it")
    featureCheck(!stroke(Int64(kVK_RightArrow)), "An arrow commits")
    featureCheck(stroke(Int64(kVK_ANSI_R)))
    featureCheck(!stroke(Int64(kVK_ANSI_R), flags: .maskCommand), "Command ends it")
    featureCheck(stroke(Int64(kVK_ANSI_R)))
    featureCheck(!stroke(Int64(kVK_ANSI_R), korean: false), "English mode has no Hangul composition")
    featureCheck(stroke(Int64(kVK_ANSI_R)))
    _ = stroke(Int64(kVK_ANSI_K), type: .keyUp)
    featureCheck(tracker.composing, "Key-up changes nothing")
    tracker.reset()
    featureCheck(!tracker.composing)

    let marker: Int64 = 77
    guard let source = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: true) else {
        featureCheck(false, "Could not create Return")
        return
    }
    source.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    guard let pulse = telegramEnterPulse(from: source, marker: marker), pulse.count == 5 else {
        featureCheck(false, "Could not create the commit pulse")
        return
    }
    featureCheck(pulse.map { $0.type } == [.keyDown, .keyUp, .keyDown, .keyUp, .keyDown])
    featureCheck(pulse.map { Int($0.getIntegerValueField(.keyboardEventKeycode)) }
        == [kVK_LeftArrow, kVK_LeftArrow, kVK_RightArrow, kVK_RightArrow, kVK_Return])
    featureCheck(pulse.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == marker
        && $0.getIntegerValueField(.keyboardEventAutorepeat) == 0 })
    featureCheck(pulse[4].flags == source.flags, "The Return copy keeps its flags")
    print("PASS: Telegram-only gating, Hangul composition tracking, and the commit-then-Return pulse")
}

#endif
