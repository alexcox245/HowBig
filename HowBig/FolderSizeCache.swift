import CryptoKit
import Foundation

// Only the last measurements persist. Freshness is tied to continuous observation
// of a visible row, so a missed change while Finder was inactive is harmless.
struct FolderSizeCache {
    static let fileURL = URL.cachesDirectory
        .appending(path: "local.howbig.FinderSizes", directoryHint: .isDirectory)
        .appending(path: "sizes-v1.plist")

    private struct Entry: Codable {
        let size: FolderSize
        let date: Date
    }

    private static let limit = 2048
    private var entries: [Data: Entry] = [:]
    private var checked: Set<String> = []
    private var unreadable: Set<String> = []

    private func key(_ path: String) -> Data {
        Data(SHA256.hash(data: Data(path.utf8)))
    }

    func size(for path: String) -> FolderSize? {
        if unreadable.contains(path) { return FolderSize(bytes: 0, incomplete: true) }
        return entries[key(path)]?.size
    }

    func needsScan(_ path: String) -> Bool { !checked.contains(path) }

    mutating func retainFreshness(for paths: Set<String>) {
        checked.formIntersection(paths)
        unreadable.formIntersection(paths)
    }

    mutating func invalidate(_ path: String) {
        checked.remove(path)
    }

    mutating func record(_ size: FolderSize?, for path: String) {
        checked.insert(path)
        unreadable.remove(path)
        let id = key(path)
        guard let size, !size.incomplete || size.bytes > 0 else {
            if size != nil { unreadable.insert(path) }
            entries.removeValue(forKey: id)
            return
        }

        entries[id] = Entry(size: size, date: Date())
        if entries.count > Self.limit, let oldest = entries.min(by: { $0.value.date < $1.value.date }) {
            entries.removeValue(forKey: oldest.key)
        }
    }

    static func load(from url: URL = fileURL) -> Self {
        var cache = Self()
        if let data = try? Data(contentsOf: url),
           let saved = try? PropertyListDecoder().decode([Data: Entry].self, from: data),
           saved.count <= limit {
            let cutoff = Date().addingTimeInterval(-30 * 86400)
            cache.entries = saved.filter { $0.value.date >= cutoff }
        }
        return cache
    }

    func save(to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try PropertyListEncoder().encode(entries).write(to: url, options: .atomic)
    }
}
