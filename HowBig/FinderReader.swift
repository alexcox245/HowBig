import AppKit
import ApplicationServices
import Foundation

struct FinderRow {
    let path: String
    let name: String
    let frame: CGRect
    let column: CGRect
    let clip: CGRect
    var favoriteTitle: CGRect? = nil
    var isFavorite: Bool { favoriteTitle != nil }
}

struct FinderSnapshot {
    let windowNumber: Int
    let rows: [FinderRow]
    let observedElements: [AXUIElement]
}

enum AX {
    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let result = value(element, name), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    static func elements(_ element: AXUIElement, _ name: String = "AXChildren") -> [AXUIElement] {
        value(element, name) as? [AXUIElement] ?? []
    }

    static func string(_ element: AXUIElement, _ name: String) -> String? {
        value(element, name) as? String
    }

    static func role(_ element: AXUIElement) -> String { string(element, "AXRole") ?? "" }

    static func frame(_ element: AXUIElement) -> CGRect? {
        var values: CFArray?
        let keys = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &values) == .success,
              let fields = values as? [AnyObject], fields.count == 2,
              CFGetTypeID(fields[0]) == AXValueGetTypeID(), CFGetTypeID(fields[1]) == AXValueGetTypeID()
        else { return nil }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(fields[0] as! AXValue, .cgPoint, &position),
              AXValueGetValue(fields[1] as! AXValue, .cgSize, &size),
              position.x.isFinite, position.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: position, size: size)
    }

    static func fileURL(_ element: AXUIElement) -> URL? {
        let raw = value(element, "AXURL")
        if let url = raw as? URL, url.isFileURL { return url }
        guard let text = raw as? String, let url = URL(string: text), url.isFileURL else { return nil }
        return url
    }
}

// Used on one serial queue so Accessibility calls never block the app's menus.
enum FinderReader {
    private static func finderWindow(in app: AXUIElement) -> AXUIElement? {
        // Quick Look can own keyboard focus while the main Finder window stays visible.
        for attribute in ["AXFocusedWindow", "AXMainWindow"] {
            guard let window = AX.element(app, attribute),
                  AX.string(window, "AXSubrole") == "AXStandardWindow",
                  AX.string(window, "AXIdentifier").map({ $0 == "FinderWindow" }) != false
            else { continue }
            return window
        }
        return nil
    }

    static func read(pid: pid_t, isCancelled: () -> Bool) -> FinderSnapshot? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard !isCancelled(),
              let window = finderWindow(in: app),
              let windowFrame = AX.frame(window),
              let windowNumber = windowNumber(pid: pid, frame: windowFrame) else { return nil }

        let (browser, sidebar) = findViews(in: window)
        var observed = [window]
        var rows: [FinderRow] = []
        var contentClip = windowFrame
        if let (outline, scroll) = sidebar, let frame = AX.frame(scroll), frame.intersects(windowFrame) {
            observed += [outline, scroll]
            if let bar = AX.element(scroll, "AXVerticalScrollBar") { observed.append(bar) }
            let viewport = frame.intersection(windowFrame)
            let visible = visibleRows(outline, viewport: viewport)
            rows = FinderFavorites.rows(viewport: viewport, visible: visible,
                                        isCancelled: isCancelled)
            // In recent versions of Finder the browser extends beneath the translucent sidebar.
            contentClip = windowFrame.divided(atDistance: viewport.maxX - windowFrame.minX,
                                              from: .minXEdge).remainder
        }
        guard !isCancelled() else { return nil }
        guard let browser, let browserFrame = AX.frame(browser) else {
            return FinderSnapshot(windowNumber: windowNumber, rows: rows, observedElements: observed)
        }
        observed.append(browser)
        let containers = columnContainers(in: browser)
        let browserClip = browserFrame.intersection(contentClip)

        for (list, viewport) in containers {
            guard !isCancelled() else { return nil }
            guard let column = AX.frame(viewport) ?? AX.frame(list) else { continue }
            let clip = column.intersection(browserClip)
            guard !clip.isEmpty else { continue }
            observed.append(list)
            if !CFEqual(list, viewport) { observed.append(viewport) }
            if let bar = AX.element(viewport, "AXVerticalScrollBar") { observed.append(bar) }
            for row in visibleRows(list, viewport: clip) {
                guard !isCancelled() else { return nil }
                let fields = AX.role(row) == "AXTextField" ? [row] : AX.elements(row).prefix(6).filter {
                    let role = AX.role($0)
                    return role == "AXTextField" || role == "AXStaticText"
                }
                guard let (field, url) = fields.lazy.compactMap({ field in
                    AX.fileURL(field).map { (field, $0) }
                }).first, url.hasDirectoryPath,
                      let frame = AX.frame(row) ?? AX.frame(field),
                      frame.midY >= clip.minY, frame.midY < clip.maxY, frame.intersects(clip) else { continue }
                let name = AX.string(field, "AXValue") ?? AX.string(field, "AXTitle") ?? url.lastPathComponent
                rows.append(FinderRow(path: url.standardizedFileURL.path, name: name, frame: frame,
                                      column: column, clip: clip))
            }
        }

        return FinderSnapshot(windowNumber: windowNumber, rows: rows, observedElements: observed)
    }

    private static func windowNumber(pid: pid_t, frame: CGRect) -> Int? {
        let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in entries {
            guard entry[kCGWindowOwnerPID as String] as? Int == Int(pid),
                  entry[kCGWindowLayer as String] as? Int == 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
            if abs(rect.minX - frame.minX) <= 2, abs(rect.minY - frame.minY) <= 2,
               abs(rect.width - frame.width) <= 2, abs(rect.height - frame.height) <= 2 {
                return entry[kCGWindowNumber as String] as? Int
            }
        }
        return nil
    }

    private static func findViews(in window: AXUIElement) -> (AXUIElement?, (AXUIElement, AXUIElement)?) {
        var browser: AXUIElement?
        var sidebar: (AXUIElement, AXUIElement)?
        var queue = [(window, 0)]
        var index = 0
        while index < queue.count && index < 100 {
            let (element, depth) = queue[index]
            index += 1
            switch AX.role(element) {
            case "AXBrowser":
                browser = element
            case "AXScrollArea":
                // Finder's sidebar is the leading scroll area of the window's split group.
                let children = AX.elements(element)
                if sidebar == nil, let outline = children.first(where: { AX.role($0) == "AXOutline" }),
                   let parent = AX.element(element, "AXParent"), AX.role(parent) == "AXSplitGroup",
                   let first = AX.elements(parent).first, CFEqual(first, element),
                   FinderFavorites.isSidebar(outline) {
                    sidebar = (outline, element)
                } else if depth < 6 {
                    queue.append(contentsOf: children.prefix(35).map { ($0, depth + 1) })
                }
            case "AXWindow", "AXSplitGroup", "AXGroup", "AXTabGroup", "AXLayoutArea":
                if depth < 6 { queue.append(contentsOf: AX.elements(element).prefix(35).map { ($0, depth + 1) }) }
            default:
                break
            }
            if browser != nil, sidebar != nil { break }
        }
        return (browser, sidebar)
    }

    private static func columnContainers(in browser: AXUIElement) -> [(AXUIElement, AXUIElement)] {
        var columns: [(AXUIElement, AXUIElement)] = []
        let explicitColumns = AX.elements(browser, "AXColumns")
        let initial = explicitColumns.isEmpty ? AX.elements(browser) : explicitColumns
        func visit(_ element: AXUIElement, viewport: AXUIElement?, depth: Int) {
            guard depth <= 5, columns.count < 24 else { return }
            switch AX.role(element) {
            case "AXList", "AXTable", "AXOutline", "AXColumn":
                columns.append((element, viewport ?? element))
            case "AXScrollArea", "AXGroup", "AXSplitGroup", "AXBrowser":
                let viewport = AX.role(element) == "AXScrollArea" ? element : viewport
                for child in AX.elements(element).prefix(60) {
                    visit(child, viewport: viewport, depth: depth + 1)
                }
            default:
                break
            }
        }
        for element in initial.prefix(60) { visit(element, viewport: nil, depth: 0) }
        return columns
    }

    private static func visibleRows(_ list: AXUIElement, viewport: CGRect) -> [AXUIElement] {
        for attribute in ["AXVisibleRows", "AXVisibleChildren"] {
            let visible = AX.elements(list, attribute)
            if !visible.isEmpty { return Array(visible.prefix(180)) }
        }

        for attribute in ["AXRows", "AXChildren"] {
            var count = 0
            guard AXUIElementGetAttributeValueCount(list, attribute as CFString, &count) == .success,
                  count > 0 else { continue }
            func range(_ start: Int, _ length: Int) -> [AXUIElement] {
                var values: CFArray?
                guard length > 0,
                      AXUIElementCopyAttributeValues(list, attribute as CFString, start, length, &values) == .success
                else { return [] }
                return values as? [AXUIElement] ?? []
            }

            if count <= 160 { return range(0, count) }

            // Some Finder versions supply only the full list. Its visual rows are ordered vertically.
            var lower = 0
            var upper = count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                guard let element = range(middle, 1).first, let frame = AX.frame(element) else { break }
                if frame.maxY < viewport.minY { lower = middle + 1 } else { upper = middle }
            }
            return range(lower, min(180, count - lower))
        }
        return []
    }

}
