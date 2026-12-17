import AppKit
import ApplicationServices

private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

@MainActor
final class FinderController {
    private struct ObservedElement {
        let element: AXUIElement
        let names: [String]
    }

    private static let finderID = "com.apple.finder"
    private let workspace = NSWorkspace.shared
    private let overlay = SizeOverlay()
    private let readerQueue = DispatchQueue(label: "local.howbig.finder", qos: .userInitiated)
    private let scanQueue = DispatchQueue(label: "local.howbig.sizes", qos: .utility, attributes: .concurrent)
    private let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB, .usePB]
        formatter.zeroPadsFractionDigits = false
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    private lazy var changes = FolderChanges { [weak self] changes in self?.filesChanged(changes) }
    private var observer: AXObserver?
    private var observed: [ObservedElement] = []
    private var eventMonitor: Any?
    private var refreshWork: DispatchWorkItem?
    private var snapshotRequest: Cancellation?
    private var snapshotInFlight = false
    private var snapshotNeeded = false
    private var snapshot: FinderSnapshot?
    private var activePID: pid_t?
    private var scans: [String: Cancellation] = [:]
    private let diskQueue = DispatchQueue(label: "local.howbig.cache", qos: .utility)
    private var cache = FolderSizeCache()
    private var pendingSave: DispatchWorkItem?
    private var changedDuringScan: Set<String> = []
    private var neededPaths: [String] = []
    private var favoritePaths: Set<String> = []
    private var scrollUntil = Date.distantPast
    private var sessionActive = true
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    var paused = false {
        didSet {
            UserDefaults.standard.set(paused, forKey: "paused")
            updateFocus()
        }
    }

    init() {
        paused = UserDefaults.standard.bool(forKey: "paused")

        // The serial reader enqueues the cache before it can deliver a Finder snapshot.
        readerQueue.async { [weak self] in
            let saved = FolderSizeCache.load()
            DispatchQueue.main.async { [weak self] in self?.cache = saved }
        }

        let notifications = workspace.notificationCenter
        listen(notifications, NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier != Self.finderID { self?.leaveFinder() }
            DispatchQueue.main.async { self?.updateFocus() }
        }
        listen(notifications, NSWorkspace.didDeactivateApplicationNotification) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == Self.finderID { self?.leaveFinder() }
        }
        listen(notifications, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] _ in
            self?.overlay.hide()
            self?.updateFocus()
        }
        listen(notifications, NSWorkspace.sessionDidResignActiveNotification) { [weak self] _ in
            self?.sessionActive = false
            self?.leaveFinder()
        }
        listen(notifications, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in
            self?.sessionActive = true
            self?.updateFocus()
        }
        listen(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { [weak self] _ in
            self?.overlay.hide()
            self?.updateFocus()
        }
    }

    private func listen(_ center: NotificationCenter, _ name: Notification.Name,
                        _ action: @escaping @MainActor @Sendable (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { action(note) }
        }
        tokens.append((center, token))
    }

    func stop() {
        leaveFinder()
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
        pendingSave?.cancel()
        if pendingSave != nil { saveCache() }
        diskQueue.sync {}
    }

    private func scheduleSave() {
        guard pendingSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.saveCache() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func saveCache() {
        pendingSave = nil
        diskQueue.async { [cache] in
            do { try cache.save() }
            catch { NSLog("How Big could not save the folder size cache.") }
        }
    }

    func updateFocus() {
        guard !paused, sessionActive,
              let finder = workspace.frontmostApplication, finder.bundleIdentifier == Self.finderID,
              AXIsProcessTrusted() else {
            leaveFinder()
            return
        }
        if activePID != finder.processIdentifier {
            leaveFinder()
            activePID = finder.processIdentifier
            startObserving(pid: finder.processIdentifier)
        }
        scheduleSnapshot()
    }

    func refreshSizes() {
        cache.retainFreshness(for: [])
        for scan in scans.values { scan.cancel() }
        updateFocus()
    }

    private func startObserving(pid: pid_t) {
        var result: AXObserver?
        let status = AXObserverCreate(pid, { _, _, notification, refcon in
            guard let refcon else { return }
            let controller = Unmanaged<FinderController>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { controller.finderChanged(notification as String) }
        }, &result)
        if status == .success, let result {
            observer = result
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(result), .commonModes)
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            let names = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                         kAXFocusedUIElementChangedNotification, kAXWindowCreatedNotification]
            for name in names {
                AXObserverAddNotification(result, app, name as CFString, Unmanaged.passUnretained(self).toOpaque())
            }
        }

        eventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.scrollWheel, .leftMouseDown, .leftMouseUp, .otherMouseUp]
        ) { [weak self] event in
            // AppKit delivers global monitor callbacks on the main thread.
            MainActor.assumeIsolated { self?.finderInput(event.type) }
        }
    }

    private func leaveFinder() {
        activePID = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            self.observer = nil
        }
        observed.removeAll()
        refreshWork?.cancel()
        refreshWork = nil
        snapshotRequest?.cancel()
        snapshotNeeded = false
        snapshot = nil
        neededPaths.removeAll()
        favoritePaths.removeAll()
        scrollUntil = .distantPast
        changes.stop()
        cache.retainFreshness(for: [])
        for scan in scans.values { scan.cancel() }
        overlay.hide()
    }

    private func finderChanged(_ name: String) {
        switch name {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
             kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification,
             kAXWindowMovedNotification, kAXWindowResizedNotification:
            overlay.hide()
            snapshot = nil
            neededPaths.removeAll()
        default:
            break
        }
        scheduleSnapshot()
    }

    private func finderInput(_ event: NSEvent.EventType) {
        guard activePID != nil else { return }
        switch event {
        case .scrollWheel:
            overlay.hide()
            scrollUntil = Date().addingTimeInterval(0.10)
        case .leftMouseDown:
            // Window and column-divider drags begin with a mouse down.
            overlay.hide()
            scrollUntil = Date().addingTimeInterval(0.14)
        case .leftMouseUp, .otherMouseUp:
            scrollUntil = .distantPast
        default:
            return
        }
        scheduleSnapshot()
    }

    private func scheduleSnapshot() {
        guard activePID != nil else { return }
        snapshotRequest?.cancel()
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshWork = nil
            self?.beginSnapshot()
        }
        refreshWork = work
        let delay = max(0.035, scrollUntil.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func beginSnapshot() {
        guard let pid = activePID else { return }
        if snapshotInFlight {
            snapshotNeeded = true
            return
        }
        snapshotInFlight = true
        let request = Cancellation()
        snapshotRequest = request
        readerQueue.async { [weak self] in
            let snapshot = FinderReader.read(pid: pid, isCancelled: { request.isCancelled })
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.snapshotInFlight = false
                if !request.isCancelled, self.activePID == pid,
                   self.workspace.frontmostApplication?.processIdentifier == pid {
                    self.apply(snapshot)
                }
                if self.snapshotNeeded {
                    self.snapshotNeeded = false
                    self.beginSnapshot()
                }
            }
        }
    }

    private func apply(_ snapshot: FinderSnapshot?) {
        self.snapshot = snapshot
        updateObservedElements(snapshot?.observedElements ?? [])
        let rows = snapshot?.rows ?? []
        let byColumn = rows.sorted {
            if $0.column.maxX == $1.column.maxX { return $0.frame.midY < $1.frame.midY }
            return $0.column.maxX > $1.column.maxX
        }
        var unique = Set<String>()
        neededPaths = byColumn.compactMap { row in
            guard SizeOverlay.label(for: row, text: "0 KB") != nil, unique.insert(row.path).inserted else { return nil }
            return row.path
        }
        let paths = Set(neededPaths)
        favoritePaths = Set(rows.filter(\.isFavorite).map(\.path))
        for (path, scan) in scans where !paths.contains(path) { scan.cancel() }

        cache.retainFreshness(for: paths)
        // Watch Favorites directly. Watching the parent of Applications would cover the entire disk.
        let parents = Set(paths.map { path in
            favoritePaths.contains(path) ? path : (path as NSString).deletingLastPathComponent
        })
        let roots = parents.filter { path in
            !parents.contains { parent in parent != path && path.hasPrefix(parent == "/" ? "/" : parent + "/") }
        }
        changes.watch(roots)
        render()
        startScans()
    }

    private func updateObservedElements(_ elements: [AXUIElement]) {
        guard let observer else { return }
        for item in observed where !elements.contains(where: { CFEqual($0, item.element) }) {
            for name in item.names { AXObserverRemoveNotification(observer, item.element, name as CFString) }
        }
        observed.removeAll { item in !elements.contains(where: { CFEqual($0, item.element) }) }

        for (index, element) in elements.enumerated() where !observed.contains(where: { CFEqual($0.element, element) }) {
            let names: [String]
            if index == 0 {
                names = [kAXUIElementDestroyedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
                         kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                         kAXTitleChangedNotification, kAXLayoutChangedNotification]
            } else {
                names = [kAXSelectedChildrenChangedNotification, kAXSelectedRowsChangedNotification,
                         kAXValueChangedNotification, kAXLayoutChangedNotification,
                         kAXRowExpandedNotification, kAXRowCollapsedNotification, kAXRowCountChangedNotification]
            }
            let added = names.filter { name in
                AXObserverAddNotification(observer, element, name as CFString,
                                          Unmanaged.passUnretained(self).toOpaque()) == .success
            }
            observed.append(ObservedElement(element: element, names: added))
        }
    }

    private func filesChanged(_ changes: [FolderChanges.Change]?) {
        guard activePID != nil else { return }
        let affected: (String) -> Bool = { path in changes?.contains { $0.affects(path) } ?? true }
        var needsRefresh = false
        for path in neededPaths where affected(path) {
            cache.invalidate(path)
            // Let a large scan finish even if the folder changes continuously.
            if scans[path] != nil { changedDuringScan.insert(path) }
            needsRefresh = true
        }
        if needsRefresh { scheduleSnapshot() }
    }

    private func startScans() {
        guard activePID != nil, workspace.frontmostApplication?.processIdentifier == activePID,
              scans.count < 2 else { return }
        // Fill blank rows first. Give a Favorite a chance to finish even in a busy column.
        var waiting = neededPaths.filter { cache.needsScan($0) && scans[$0] == nil }
        while scans.count < 2, !waiting.isEmpty {
            let missing = waiting.filter { cache.size(for: $0) == nil }
            let candidates = missing.isEmpty ? waiting : missing
            let preferFavorite = scans.count == 1 && favoritePaths.isDisjoint(with: scans.keys)
            let path = candidates.first { favoritePaths.contains($0) == preferFavorite } ?? candidates[0]
            waiting.removeAll { $0 == path }
            let scan = Cancellation()
            scans[path] = scan
            scanQueue.async { [weak self] in
                let size = FolderSize.read(path: path, isCancelled: { scan.isCancelled })
                DispatchQueue.main.async { [weak self] in
                    self?.finishScan(path, scan: scan, size: size)
                }
            }
        }
    }

    private func finishScan(_ path: String, scan: Cancellation, size: FolderSize?) {
        scans.removeValue(forKey: path)
        let changed = changedDuringScan.remove(path) != nil
        if !scan.isCancelled, activePID != nil {
            cache.record(size, for: path)
            if changed { cache.invalidate(path) }
            scheduleSave()
            render()
        }
        startScans()
    }

    private func render() {
        guard let snapshot, let pid = activePID, scrollUntil <= Date(),
              workspace.frontmostApplication?.processIdentifier == pid else { overlay.hide(); return }
        let labels = snapshot.rows.compactMap { row -> SizeOverlay.Label? in
            guard let size = cache.size(for: row.path) else { return nil }
            let text = size.incomplete
                ? (size.bytes == 0 ? "—" : "≥ " + formatter.string(fromByteCount: size.bytes))
                : formatter.string(fromByteCount: size.bytes)
            return SizeOverlay.label(for: row, text: text)
        }
        overlay.show(labels: labels, above: snapshot.windowNumber)
    }
}
