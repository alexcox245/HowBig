import CoreServices
import Darwin
import Foundation

struct FolderSize: Codable, Equatable {
    let bytes: Int64
    let incomplete: Bool

    static func read(path: String, isCancelled: () -> Bool) -> FolderSize? {
        guard !isCancelled() else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return nil }
        guard !isCancelled(), let pathBuffer = strdup(path) else { return nil }
        defer { free(pathBuffer) }
        var paths: [UnsafeMutablePointer<CChar>?] = [pathBuffer, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            return FolderSize(bytes: 0, incomplete: true)
        }
        defer { fts_close(tree) }

        struct FileID: Hashable {
            let device: dev_t
            let inode: ino_t
        }

        var countedLinks = Set<FileID>()
        var bytes: Int64 = 0
        var incomplete = false
        var foundDirectory = false

        while !isCancelled() {
            errno = 0
            guard let entry = fts_read(tree) else {
                if errno != 0 { incomplete = true }
                return foundDirectory || incomplete ? FolderSize(bytes: bytes, incomplete: incomplete) : nil
            }

            let item = entry.pointee
            switch Int32(item.fts_info) {
            case FTS_D:
                if item.fts_level == 0 { foundDirectory = true }
            case FTS_F:
                guard let metadata = item.fts_statp?.pointee else {
                    incomplete = true
                    continue
                }
                if metadata.st_nlink > 1 {
                    let id = FileID(device: metadata.st_dev, inode: metadata.st_ino)
                    guard countedLinks.insert(id).inserted else { continue }
                }
                let (allocated, blockOverflow) = Int64(clamping: metadata.st_blocks).multipliedReportingOverflow(by: 512)
                let (total, sumOverflow) = bytes.addingReportingOverflow(allocated)
                bytes = blockOverflow || sumOverflow ? .max : total
            case FTS_DNR, FTS_ERR, FTS_NS, FTS_DC:
                incomplete = true
            default:
                break
            }
        }
        return nil
    }
}

final class FolderChanges {
    struct Change {
        let path: String
        let recursive: Bool

        func affects(_ folder: String) -> Bool {
            folder == path || path.hasPrefix(folder == "/" ? "/" : folder + "/")
                || (recursive && folder.hasPrefix(path == "/" ? "/" : path + "/"))
        }
    }

    private var stream: FSEventStreamRef?
    private var roots: Set<String> = []
    private let onChange: ([Change]?) -> Void

    init(onChange: @escaping ([Change]?) -> Void) {
        self.onChange = onChange
    }

    func watch(_ paths: Set<String>) {
        guard roots != paths else { return }
        stop()
        guard !paths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
            copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagIgnoreSelf
        guard let stream = FSEventStreamCreate(
            nil, { _, info, count, eventPaths, eventFlags, _ in
                guard let info else { return }
                let watcher = Unmanaged<FolderChanges>.fromOpaque(info).takeUnretainedValue()
                let paths = Unmanaged<NSArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
                let lostEvents = kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                    | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged
                let subtree = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagItemIsDir
                var changes: [Change] = []
                for index in 0..<min(count, paths.count) {
                    let flags = Int(eventFlags[index])
                    if flags & lostEvents != 0 {
                        watcher.onChange(nil)
                        return
                    }
                    let relevant = kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                        | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified
                        | kFSEventStreamEventFlagItemCloned | kFSEventStreamEventFlagItemInodeMetaMod
                        | kFSEventStreamEventFlagMustScanSubDirs
                    if flags & relevant != 0 {
                        changes.append(Change(path: paths[index], recursive: flags & subtree != 0))
                    }
                }
                if !changes.isEmpty { watcher.onChange(changes) }
            }, &context, paths.sorted() as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.75, FSEventStreamCreateFlags(flags)
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, .main)
        if FSEventStreamStart(stream) {
            self.stream = stream
            roots = paths
        } else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        roots.removeAll()
    }

    deinit { stop() }
}
