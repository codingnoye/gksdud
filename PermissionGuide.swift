import AppKit

// How to allow Accessibility, shown beside System Settings until it is allowed: dragging the app into the list adds and
// allows it at once, without looking for its switch. Not from macOS 27.3, whose list takes no drag.
final class PermissionGuide: NSObject, NSWindowDelegate {
    static func takesDrag(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        version.majorVersion < 27 || version.majorVersion == 27 && version.minorVersion < 3
    }
    static let settings = "com.apple.systempreferences"
    static let text = "위 아이콘을 권한 목록에 드래그해 주세요."
    // Beside the window where it fits, level with its top: to its right, then its left. Else at the screen edge on the side
    // with more room and at the bottom, over as little of the window as it takes. Cocoa coordinates.
    static func origin(size: NSSize, beside window: NSRect, in screen: NSRect, gap: CGFloat = 12) -> NSPoint {
        let top = min(max(window.maxY - size.height, screen.minY), screen.maxY - size.height)
        if window.maxX + gap + size.width <= screen.maxX { return NSPoint(x: window.maxX + gap, y: top) }
        if window.minX - gap - size.width >= screen.minX { return NSPoint(x: window.minX - gap - size.width, y: top) }
        let right = screen.maxX - window.maxX >= window.minX - screen.minX
        return NSPoint(x: right ? screen.maxX - size.width : screen.minX, y: max(window.minY, screen.minY))
    }

    var trusted: () -> Bool = { AXIsProcessTrusted() }
    private(set) var panel: NSPanel?
    private var timer: Timer?
    private var deadline = Date.distantPast
    private var sawSettings = false

    // After the request, whose own window offers System Settings.
    func start(takesDrag: Bool = PermissionGuide.takesDrag()) {
        guard takesDrag, !trusted() else { return }
        stop()
        panel = makePanel()
        deadline = Date().addingTimeInterval(600)
        sawSettings = false
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    func stop() {
        timer?.invalidate(); timer = nil
        panel?.delegate = nil; panel?.orderOut(nil); panel = nil
    }
    func windowWillClose(_ notification: Notification) { timer?.invalidate(); timer = nil; panel = nil }

    private func tick() {
        guard let panel else { return }
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.settings).first
        // Allowed, given up, or System Settings was quit.
        if trusted() || Date() > deadline || sawSettings && app == nil { stop(); return }
        guard let app, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let window = Self.window(of: app.processIdentifier) else { panel.orderOut(nil); return }
        sawSettings = true
        let screen = NSScreen.screens.first { $0.frame.intersects(window) }?.visibleFrame ?? window
        panel.setFrameOrigin(Self.origin(size: panel.frame.size, beside: window, in: screen))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    // The largest ordinary window of the process, which needs no permission to find.
    static func window(of pid: pid_t) -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let height = NSScreen.screens.first?.frame.height else { return nil }
        let frames = list.compactMap { entry -> CGRect? in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return frame
        }
        guard let frame = frames.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        return NSRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
    }
    func makePanel() -> NSPanel {
        let label = NSTextField(wrappingLabelWithString: Self.text)
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.preferredMaxLayoutWidth = 216; label.alignment = .center
        let stack = NSStackView(views: [AppIconSource(), label])
        stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 16, right: 16)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 248, height: 10), styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = BuildKind.current.displayName
        panel.level = .floating; panel.isFloatingPanel = true; panel.hidesOnDeactivate = false; panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.contentView = stack
        panel.setContentSize(NSSize(width: 248, height: stack.fittingSize.height))
        panel.delegate = self
        return panel
    }
}

// The app's icon, dragged out as the app itself.
final class AppIconSource: NSImageView, NSDraggingSource {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 72, height: 72))
        image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityLabel(BuildKind.appName)
        widthAnchor.constraint(equalToConstant: 72).isActive = true; heightAnchor.constraint(equalToConstant: 72).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }
}

#if TESTS
func runPermissionGuideTests() {
    func version(_ major: Int, _ minor: Int) -> OperatingSystemVersion { OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0) }
    precondition(PermissionGuide.takesDrag(version(15, 6)) && PermissionGuide.takesDrag(version(27, 2)))
    precondition(!PermissionGuide.takesDrag(version(27, 3)) && !PermissionGuide.takesDrag(version(28, 0)))
    let screen = NSRect(x: 0, y: 0, width: 1000, height: 700), size = NSSize(width: 200, height: 100)
    // Right of the window with its top, then left, then inside the lower right corner.
    precondition(PermissionGuide.origin(size: size, beside: NSRect(x: 100, y: 100, width: 600, height: 500), in: screen) == NSPoint(x: 712, y: 500))
    precondition(PermissionGuide.origin(size: size, beside: NSRect(x: 300, y: 100, width: 690, height: 500), in: screen) == NSPoint(x: 88, y: 500))
    precondition(PermissionGuide.origin(size: size, beside: NSRect(x: 100, y: 100, width: 800, height: 500), in: screen) == NSPoint(x: 800, y: 100))
    precondition(PermissionGuide.origin(size: size, beside: NSRect(x: 150, y: 100, width: 800, height: 500), in: screen) == NSPoint(x: 0, y: 100))
    precondition(PermissionGuide.origin(size: size, beside: NSRect(x: 100, y: 400, width: 600, height: 500), in: screen).y == 600)
    // Allowed already, or a list that takes no drag: nothing is shown. Otherwise the panel waits for System Settings.
    let guide = PermissionGuide()
    guide.trusted = { true }
    guide.start(takesDrag: true)
    precondition(guide.panel == nil)
    guide.trusted = { false }
    guide.start(takesDrag: false)
    precondition(guide.panel == nil)
    guide.start(takesDrag: true)
    precondition(guide.panel != nil && guide.panel?.isVisible == false)
    guide.stop()
    precondition(guide.panel == nil)
}
#endif
