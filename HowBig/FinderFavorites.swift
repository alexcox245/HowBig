import AppKit
import CoreServices

// Finder exposes the title and bounds of a sidebar item, but often omits AXURL.
// Resolve only visible names, without opening a volume or interacting with the user.
enum FinderFavorites {
    private static let headerName: String = {
        let finder = Bundle(url: URL(filePath: "/System/Library/CoreServices/Finder.app"))
        return finder?.localizedString(forKey: "SD8.1", value: "Favorites", table: "LocalizableMerged")
            ?? "Favorites"
    }()

    private static func field(in row: AXUIElement) -> AXUIElement? {
        guard let cell = AX.elements(row).first else { return nil }
        return AX.element(cell, "AXTitleUIElement") ?? AX.elements(cell).first {
            ["AXStaticText", "AXTextField"].contains(AX.role($0))
        }
    }

    static func isSidebar(_ outline: AXUIElement) -> Bool {
        // Avoid fetching an entire Finder List View just to distinguish it from the sidebar.
        var rows: CFArray?
        guard AXUIElementCopyAttributeValues(outline, "AXRows" as CFString, 0, 8, &rows) == .success,
              let firstRows = rows as? [AXUIElement] else { return false }
        return firstRows.contains { row in
            guard let title = field(in: row) else { return false }
            return AX.string(title, "AXIdentifier") == "xSidebarHeader"
                || AX.string(title, "AXValue") == headerName
        }
    }

    static func rows(viewport: CGRect, visible: [AXUIElement],
                     isCancelled: () -> Bool) -> [FinderRow] {
        var favorites: [(name: String, frame: CGRect, title: CGRect, url: URL?)] = []
        var previousHeader: AXUIElement?
        var inFavorites = false
        for row in visible {
            guard !isCancelled() else { return [] }
            guard let header = AX.element(row, "AXDisclosedByRow") else { continue }
            if previousHeader.map({ CFEqual(header, $0) }) != true {
                previousHeader = header
                inFavorites = field(in: header).flatMap { AX.string($0, "AXValue") } == headerName
            }
            guard inFavorites, let frame = AX.frame(row),
                  frame.midY >= viewport.minY, frame.midY < viewport.maxY,
                  let title = field(in: row), let titleFrame = AX.frame(title),
                  let name = AX.string(title, "AXValue"), !name.isEmpty else { continue }
            favorites.append((name, frame, titleFrame, AX.fileURL(title) ?? AX.fileURL(row)))
        }

        let unresolved = favorites.filter { $0.url == nil }.map(\.name)
        let paths = resolve(Set(unresolved), isCancelled: isCancelled)
        return favorites.compactMap { item in
            guard let url = item.url ?? paths[item.name], url.hasDirectoryPath else { return nil }
            return FinderRow(path: url.standardizedFileURL.path, name: item.name, frame: item.frame,
                             column: viewport, clip: viewport, favoriteTitle: item.title)
        }
    }

    // This legacy system list is the fallback for custom Favorites without an AXURL.
    private static func resolve(_ names: Set<String>, isCancelled: () -> Bool) -> [String: URL] {
        guard !names.isEmpty, !isCancelled(),
              let list = LSSharedFileListCreate(nil, kLSSharedFileListFavoriteItems.takeUnretainedValue(), nil)?
                .takeRetainedValue(),
              let items = LSSharedFileListCopySnapshot(list, nil)?.takeRetainedValue() as? [LSSharedFileListItem]
        else { return [:] }

        let flags = UInt32(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes)
        var matches: [String: Set<URL>] = [:]
        for item in items {
            guard !isCancelled() else { return [:] }
            let name = LSSharedFileListItemCopyDisplayName(item).takeRetainedValue() as String
            guard names.contains(name),
                  let url = LSSharedFileListItemCopyResolvedURL(item, flags, nil)?.takeRetainedValue() as URL?,
                  url.isFileURL, url.hasDirectoryPath else { continue }
            matches[name, default: []].insert(url.standardizedFileURL)
        }
        // Never guess between two folders that have the same sidebar title.
        return matches.compactMapValues { $0.count == 1 ? $0.first : nil }
    }
}
