import XCTest
@testable import OpenZiloShared

final class MemoArchiveTests: XCTestCase {
    func testRetention() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MemoArchive(folder: folder)
        let now = Date(timeIntervalSince1970: 1800000000)
        let pcm = Data(repeating: 4, count: 640)
        let id = try store.add(pcm: pcm, now: now)
        let pending = try store.add(pcm: pcm, now: now)
        let kept = try store.add(pcm: pcm, now: now)
        let wav = try Data(contentsOf: store.audioURL(id))
        XCTAssertEqual(wav.count, 44 + pcm.count)
        XCTAssertEqual(Data(wav.dropFirst(44)), pcm)
        try store.transcribed(pending, text: " \n", now: now)
        try store.transcribed(kept, text: "Keep me", now: now)
        try store.setKeep(kept, true)
        let recognized = now.addingTimeInterval(86400)
        try store.transcribed(id, text: "会议 Friday", now: recognized)
        let expiry = recognized.addingTimeInterval(30 * 86400)
        try store.clean(now: expiry.addingTimeInterval(-1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(id).path))
        let reopened = MemoArchive(folder: folder)
        try reopened.clean(now: expiry)
        try reopened.clean(now: expiry)
        let items = try reopened.list()
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.first { $0.id == id }?.text, "会议 Friday")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(id).path))
        for other in [pending, kept] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(other).path))
            XCTAssertNil(items.first { $0.id == other }?.expires)
        }
        try reopened.delete(kept)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(kept).path))
        XCTAssertEqual(try reopened.list().count, 2)
        XCTAssertThrowsError(try reopened.add(pcm: Data()))
    }
}
