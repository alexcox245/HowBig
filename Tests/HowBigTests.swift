import AppKit
import XCTest

final class HowBigTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testRelaunchUsesSavedValuesUntilScanCompletes() throws {
        let root = try temporaryFolder()
        let folder = root.appending(path: "Private Documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = root.appending(path: "cache/sizes.plist")
        let path = folder.path
        var cache = FolderSizeCache()
        let original = try XCTUnwrap(FolderSize.read(path: path) { false })
        XCTAssertEqual(original, FolderSize(bytes: 0, incomplete: false))
        cache.record(original, for: path)
        try cache.save(to: url)
        XCTAssertNil(try Data(contentsOf: url).range(of: Data(path.utf8)))

        try Data(repeating: 42, count: 65536).write(to: folder.appending(path: "new-file"))
        var relaunched = FolderSizeCache.load(from: url)
        XCTAssertTrue(relaunched.needsScan(path))
        XCTAssertEqual(relaunched.size(for: path), original)
        let updated = try XCTUnwrap(FolderSize.read(path: path) { false })
        XCTAssertGreaterThan(updated.bytes, original.bytes)
        relaunched.record(updated, for: path)
        XCTAssertFalse(relaunched.needsScan(path))
        try relaunched.save(to: url)
        XCTAssertEqual(FolderSizeCache.load(from: url).size(for: path), updated)
    }

    func testObservationAndInvalidationKeepLastKnownSize() {
        var cache = FolderSizeCache()
        let size = FolderSize(bytes: 123, incomplete: true)
        cache.record(size, for: "/A")
        cache.record(size, for: "/B")
        cache.retainFreshness(for: ["/A"])
        XCTAssertFalse(cache.needsScan("/A"))
        XCTAssertTrue(cache.needsScan("/B"))
        XCTAssertEqual(cache.size(for: "/B"), size)
        cache.invalidate("/A")
        XCTAssertTrue(cache.needsScan("/A"))
        XCTAssertEqual(cache.size(for: "/A"), size)
        cache.record(size, for: "/A")
        cache.retainFreshness(for: [])
        XCTAssertTrue(cache.needsScan("/A"))
        XCTAssertEqual(cache.size(for: "/A"), size)
    }

    func testUnavailableFoldersAndCorruptCache() throws {
        let url = try temporaryFolder().appending(path: "cache")
        var cache = FolderSizeCache()
        cache.record(FolderSize(bytes: 100, incomplete: false), for: "/A")
        cache.record(FolderSize(bytes: 0, incomplete: true), for: "/A")
        cache.record(nil, for: "/B")
        XCTAssertFalse(cache.needsScan("/B"))
        XCTAssertNil(cache.size(for: "/B"))
        XCTAssertEqual(cache.size(for: "/A"), FolderSize(bytes: 0, incomplete: true))
        try cache.save(to: url)
        XCTAssertNil(FolderSizeCache.load(from: url).size(for: "/A"))
        try Data("bad cache".utf8).write(to: url)
        XCTAssertTrue(FolderSizeCache.load(from: url).needsScan("/A"))
    }

    func testNestedChangesRespectFolderBoundaries() {
        let event = FolderChanges.Change(path: "/Projects/Docs", recursive: true)
        XCTAssertTrue(event.affects("/Projects"))
        XCTAssertTrue(event.affects("/Projects/Docs/Images"))
        XCTAssertFalse(event.affects("/Projects/Docs2"))
        XCTAssertFalse(event.affects("/Project"))
    }

    func testFavoriteLabelsAlignAndRespectAvailableSpace() throws {
        func label(_ name: String, width: CGFloat) -> SizeOverlay.Label? {
            let frame = CGRect(x: 0, y: 100, width: width, height: 40)
            let title = CGRect(x: 47, y: 110, width: width - 64, height: 21)
            let row = FinderRow(path: "/test", name: name, frame: frame,
                                column: frame, clip: frame, favoriteTitle: title)
            return SizeOverlay.label(for: row, text: "123.45 GB")
        }
        let first = try XCTUnwrap(label("Documents", width: 304))
        let second = try XCTUnwrap(label("Projects 2026", width: 304))
        XCTAssertEqual(first.right, second.right)
        XCTAssertEqual(first.centerY, 120)
        XCTAssertNil(label("Projects 2026", width: 155))
    }
}
