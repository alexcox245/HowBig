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
        permissionItem = addItem("Enable Accessibility…", action: #selector(enableAccessibility), to: menu)
        pauseItem = addItem("Pause Folder Sizes", action: #selector(togglePause), to: menu)
        _ = addItem("Refresh Folder Sizes", action: #selector(refresh), to: menu)
        menu.addItem(.separator())
        _ = addItem("Quit How Big", action: #selector(quit), to: menu)
        statusItem.menu = menu
        controller.updateFocus()

        if !AXIsProcessTrusted(), !UserDefaults.standard.bool(forKey: "didShowWelcome") {
            UserDefaults.standard.set(true, forKey: "didShowWelcome")
            DispatchQueue.main.async { [weak self] in self?.showWelcome() }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        let trusted = AXIsProcessTrusted()
        permissionItem.isHidden = trusted
        pauseItem.title = controller.paused ? "Resume Folder Sizes" : "Pause Folder Sizes"
        controller.updateFocus()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.updateFocus()
        if !AXIsProcessTrusted() { showWelcome() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { controller.stop() }

    private func addItem(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func showWelcome() {
        let alert = NSAlert()
        alert.messageText = "Show folder sizes in Finder"
        alert.informativeText = "How Big uses Accessibility to find visible folders in Finder’s Column View and Favorites sidebar. It saves sizes locally and updates them while Finder is in front."
        alert.addButton(withTitle: "Enable Accessibility…")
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
