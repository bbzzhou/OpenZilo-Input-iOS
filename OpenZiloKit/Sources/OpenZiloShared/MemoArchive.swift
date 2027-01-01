import Foundation

/// App-private storage. Never use the keyboard's shared container here.
public struct VoiceMemo: Codable, Identifiable, Equatable {
    public let id: UUID
    public let created: Date
    public fileprivate(set) var text: String
    public fileprivate(set) var recognized: Date?
    public fileprivate(set) var keep: Bool
    public fileprivate(set) var hasAudio: Bool
    public var expires: Date? {
        guard !keep, hasAudio, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return recognized?.addingTimeInterval(30 * 86400)
    }
}

public struct MemoArchive {
    private let folder: URL
    public init(folder: URL) { self.folder = folder }
    private func url(_ id: UUID, _ ext: String) -> URL {
        folder.appendingPathComponent(id.uuidString).appendingPathExtension(ext)
    }
    private func save(_ memo: VoiceMemo) throws {
        try JSONEncoder().encode(memo).write(to: url(memo.id,"json"), options: [.atomic, .completeFileProtection])
    }
    private func get(_ id: UUID) throws -> VoiceMemo {
        let item = try JSONDecoder().decode(VoiceMemo.self, from: Data(contentsOf: url(id,"json")))
        guard item.id == id else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }
    public func list() throws -> [VoiceMemo] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var root = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
            .map { try get($0) }.sorted { $0.created > $1.created }
    }
    @discardableResult public func add(pcm: Data, now: Date = Date()) throws -> UUID {
        guard !pcm.isEmpty, pcm.count % 2 == 0, pcm.count <= 1_920_000 else { throw CocoaError(.fileReadCorruptFile) }
        _ = try list()
        let id = UUID()
        let audio = url(id,"wav")
        try Self.wave(pcm).write(to: audio, options: [.atomic, .completeFileProtection])
        do {
            try save(VoiceMemo(id: id, created: now, text: "", recognized: nil, keep: false, hasAudio: true))
        } catch {
            try? FileManager.default.removeItem(at: audio)
            throw error
        }
        return id
    }
    public func audioURL(_ id: UUID) -> URL { url(id,"wav") }
    public func transcribed(_ id: UUID, text: String, now: Date = Date()) throws {
        var item = try get(id)
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard item.recognized == nil, !clean.isEmpty else { return }
        item.text = clean
        item.recognized = now
        try save(item)
    }
    public func setKeep(_ id: UUID, _ keep: Bool) throws {
        var item = try get(id)
        guard item.hasAudio else { return }
        item.keep = keep
        try save(item)
    }
    private func removeAudio(_ id: UUID) throws {
        do { try FileManager.default.removeItem(at: audioURL(id)) }
        catch let e as CocoaError where e.code == .fileNoSuchFile { }
    }
    public func delete(_ id: UUID) throws {
        try removeAudio(id)
        try FileManager.default.removeItem(at: url(id,"json"))
    }
    public func clean(now: Date = Date()) throws {
        for var item in try list() {
            guard let expiry = item.expires, now >= expiry else { continue }
            try removeAudio(item.id)
            item.hasAudio = false
            try save(item)
        }
    }
    // Mono signed 16-bit little-endian PCM, 16 kHz.
    private static func wave(_ pcm: Data) -> Data {
        var bytes = Data("RIFF".utf8)
        func put(_ n: Int, _ width: Int = 4) {
            for i in 0..<width { bytes.append(UInt8(truncatingIfNeeded: n >> (8 * i))) }
        }
        put(36 + pcm.count)
        bytes.append(Data("WAVEfmt ".utf8))
        put(16); put(1,2); put(1,2); put(16000); put(32000); put(2,2); put(16,2)
        bytes.append(Data("data".utf8)); put(pcm.count); bytes.append(pcm)
        return bytes
    }
}
