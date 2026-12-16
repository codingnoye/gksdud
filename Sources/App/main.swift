import AppKit

if CommandLine.arguments.dropFirst().first == "--install-update" {
    do { try UpdateInstaller.runHelper(CommandLine.arguments) } catch { fputs("Update helper failed: \(error.localizedDescription)\n", stderr); exit(1) }
} else {
    #if TESTS
    if runTestMode() { exit(0) }
    #endif
    // Before this launch changes anything, permissions included.
    if !InstanceLock.claim() { fputs("gksdud가 이미 실행 중입니다.\n", stderr); exit(0) }
    // Before anything asks about Accessibility, so that the first answer is already for this build.
    let askForPermission = UpdateValidation.forgetSelfSignedPermissions(defaults: .standard)
    let app = NSApplication.shared
    let delegate = AppDelegate()
    delegate.askForPermission = askForPermission
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
