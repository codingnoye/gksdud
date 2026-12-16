import AppKit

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
