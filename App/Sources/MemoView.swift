import SwiftUI
import AVFoundation
import OpenZiloShared
import OpenZiloSpeech
import OpenZiloDictation

@MainActor @Observable
final class MemoBook {
    private let archive = MemoArchive(folder: URL.applicationSupportDirectory.appendingPathComponent("RingMemos"))
    var items: [VoiceMemo] = []
    var armed = false
    var recording = false
    var busy = false
    var errorText: String?
    var playing: UUID?
    private var player: AVAudioPlayer?
    private var playbackTask: Task<Void, Never>?
    func refresh() {
        do {
            try archive.clean()
            items = try archive.list()
            if let playing, !items.contains(where: { $0.id == playing && $0.hasAudio }) { stop() }
        } catch { errorText = error.localizedDescription }
    }
    func stop() {
        playbackTask?.cancel()
        player?.stop()
        player = nil
        playing = nil
    }
    func play(_ id: UUID) {
        let current = playing
        stop()
        guard current != id else { return }
        do {
            let audio = try AVAudioPlayer(contentsOf: archive.audioURL(id))
            guard audio.play() else { throw CocoaError(.fileReadUnknown) }
            player = audio
            playing = id
            playbackTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(audio.duration * 1e9))
                if !Task.isCancelled { self?.stop() }
            }
        } catch { errorText = error.localizedDescription }
    }
    func keep(_ item: VoiceMemo) {
        do { try archive.setKeep(item.id, !item.keep); refresh() }
        catch { errorText = error.localizedDescription }
    }
    func delete(_ item: VoiceMemo) {
        stop()
        do { try archive.delete(item.id); refresh() }
        catch { errorText = error.localizedDescription }
    }
    func saveAudio(_ pcm: Data) throws -> UUID {
        let id = try archive.add(pcm: pcm)
        refresh()
        return id
    }
    func finish(_ id: UUID, text: String) {
        do { try archive.transcribed(id, text: text); refresh() }
        catch { errorText = error.localizedDescription }
    }
    func retry(_ item: VoiceMemo, engine: LocalSpeech) async {
        guard !busy, !recording, !armed else { return }
        busy = true
        defer { busy = false }
        do {
            let wav = try Data(contentsOf: archive.audioURL(item.id))
            guard wav.count > 44 else { throw CocoaError(.fileReadCorruptFile) }
            let text = try await engine.recognize(Data(wav.dropFirst(44)), sampleRate: 16000)
            finish(item.id, text: text)
            if text.isEmpty { errorText = "No speech recognized. Audio kept." }
        } catch { errorText = error.localizedDescription }
    }
}

@MainActor
struct MemoView: View {
    let service: DictationService
    private var book: MemoBook { service.memos }
    @State private var query = ""
    @State private var deleting: VoiceMemo?
    @Environment(\.scenePhase) private var phase
    var body: some View {
        let state = book
        NavigationStack {
            List {
                Section {
                    Button {
                        book.stop()
                        book.armed.toggle()
                    } label: {
                        Label(book.recording ? "Recording…" : book.busy ? "Processing…" : book.armed ? "Cancel • hold ring to speak" : "Record a memo",
                              systemImage: book.armed ? "xmark.circle" : "waveform.circle")
                    }
                    .disabled(book.recording || book.busy || (!book.armed && !service.memoReady))
                    if !service.memoReady && !book.recording && !book.busy {
                        Text("Connect your ring, enable Dictation and download speech models in Dictation.").font(.footnote)
                    }
                } footer: {
                    Text("Stay here and hold the ring for up to 60 seconds. One memo per tap. Saved on this iPhone only, excluded from backup. Audio expires 30 days after transcription unless kept. Text stays until deleted.")
                }
                if book.items.isEmpty {
                    ContentUnavailableView("No memos yet", systemImage: "waveform")
                }
                ForEach(book.items.filter { query.isEmpty || $0.text.localizedCaseInsensitiveContains(query) }) { item in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.created.formatted()).font(.caption).foregroundStyle(.secondary)
                        Text(item.text.isEmpty ? "Audio saved • awaiting transcription" : item.text)
                            .textSelection(.enabled)
                        HStack {
                            if item.hasAudio {
                                Button(book.playing == item.id ? "Stop" : "Play") { book.play(item.id) }
                                if !item.keep { Button("Keep audio") { book.keep(item) } } else { Text("Kept").font(.caption) }
                                if item.recognized == nil {
                                    Button("Retry") { Task { await service.retryMemo(item) } }
                                }
                            } else { Text("Transcript only").font(.caption) }
                            Spacer()
                            if !item.text.isEmpty { ShareLink(item: item.text) }
                            Button(role: .destructive) { deleting = item } label: { Image(systemName: "trash") }
                        }.buttonStyle(.borderless).disabled(book.busy || book.recording || book.armed)
                        if let date = item.expires {
                            Text("Audio expires \(date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 6)
                }
            }
            .navigationTitle("Memos")
            .searchable(text: $query)
            .onAppear { book.refresh() }
            .onDisappear { book.armed = false; book.stop() }
            .onChange(of: phase) { _, value in
                if value != .active { book.armed = false; book.stop() }
            }
            .alert("Delete this memo and its audio?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
                Button("Delete", role: .destructive) { book.delete(item) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Memos", isPresented: Binding(get: { state.errorText != nil }, set: { if !$0 { state.errorText = nil } })) {
                Button("OK") { state.errorText = nil }
            } message: { Text(state.errorText ?? "") }
        }
    }
}
