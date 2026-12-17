import AppKit
import ApplicationServices

@main
@MainActor
final class HowBig: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = FinderController()
    private var statusItem: NSStatusItem!
    private var permissionItem: NSMenuItem!
    private var pauseItem: NSMenuItem!

    static func main() {
        let app = NSApplication.shared
        let delegate = HowBig()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "folder", accessibilityDescription: "How Big")
        icon?.isTemplate = true
        statusItem.button?.image = icon
        statusItem.button?.toolTip = "How Big · Finder folder sizes"
        statusItem.button?.setAccessibilityLabel("How Big")

        let menu = NSMenu(title: "How Big")
        menu.delegate = self
        permissionItem = addItem("Accessibility Permission Required…", action: #selector(showPermissionHelp), to: menu)
        pauseItem = addItem("Pause Folder Sizes", action: #selector(togglePause), to: menu)
        _ = addItem("Refresh Folder Sizes", action: #selector(refresh), to: menu)
        menu.addItem(.separator())
        _ = addItem("Quit How Big", action: #selector(quit), to: menu)
        statusItem.menu = menu
        updatePermissionStatus()
        controller.updateFocus()

        // A previous build may have been granted access with a different signature.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let permissionHelpKey = "lastVersionShownAccessibilityHelp"
        if !AXIsProcessTrusted(), UserDefaults.standard.string(forKey: permissionHelpKey) != version {
            UserDefaults.standard.set(version, forKey: permissionHelpKey)
            DispatchQueue.main.async { [weak self] in self?.showPermissionHelp() }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        updatePermissionStatus()
        pauseItem.title = controller.paused ? "Resume Folder Sizes" : "Pause Folder Sizes"
        controller.updateFocus()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        updatePermissionStatus()
        controller.updateFocus()
        if !AXIsProcessTrusted() { showPermissionHelp() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { controller.stop() }

    private func addItem(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func updatePermissionStatus() {
        let trusted = AXIsProcessTrusted()
        permissionItem.isHidden = trusted
        statusItem.button?.toolTip = trusted ? "How Big · Finder folder sizes" : "How Big · Accessibility permission required"
    }

    @objc private func showPermissionHelp() {
        guard !AXIsProcessTrusted() else { return }
        let alert = NSAlert()
        alert.messageText = "Allow this copy of How Big to read Finder"
        alert.informativeText = "Turn on How Big under Accessibility in System Settings. If it already appears enabled, remove the old entry and add this copy of How Big again."
        alert.addButton(withTitle: "Open Accessibility Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { enableAccessibility() }
    }

    @objc private func enableAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        controller.updateFocus()
    }

    @objc private func togglePause() { controller.paused.toggle() }
    @objc private func refresh() { controller.refreshSizes() }
    @objc private func quit() { NSApp.terminate(nil) }
}
