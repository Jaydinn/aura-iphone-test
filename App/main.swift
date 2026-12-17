import SwiftUI
import MediaPlayer

// A small test: can an app installed with a free Apple ID hand Apple Music an exact list of songs,
// and what can it still see once the phone has been locked?

struct Song: Codable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let seconds: Double
}

enum PlayerKind: String {
    case system = "Test 1 (Music app)"
    case own = "Test 2 (inside Aura)"
}

@MainActor
final class Tester: ObservableObject {
    @Published var lines: [String] = []
    @Published var nowPlaying = "Nothing yet"
    @Published var busy = false

    let songs: [Song]
    private let system = MPMusicPlayerController.systemMusicPlayer
    private let own = MPMusicPlayerController.applicationQueuePlayer
    private var kind: PlayerKind?
    private var leftAt: Date?
    private var leftIndex = 0
    private var leftTime = 0.0
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("results.txt")

    private var player: MPMusicPlayerController? {
        switch kind {
        case .system: return system
        case .own: return own
        case nil: return nil
        }
    }

    init() {
        if let url = Bundle.main.url(forResource: "songs", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([Song].self, from: data) {
            songs = list
        } else {
            songs = []
        }
        if let old = try? String(contentsOf: file, encoding: .utf8) {
            lines = old.split(separator: "\n").map(String.init)
        }
        for p in [system, own as MPMusicPlayerController] {
            p.beginGeneratingPlaybackNotifications()
            NotificationCenter.default.addObserver(forName: .MPMusicPlayerControllerNowPlayingItemDidChange, object: p, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.changed(p, "song changed") }
            }
            NotificationCenter.default.addObserver(forName: .MPMusicPlayerControllerPlaybackStateDidChange, object: p, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.changed(p, "state changed") }
            }
        }
        log("Opened on iOS \(UIDevice.current.systemVersion), \(songs.count) songs loaded")
    }

    func log(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let away = UIApplication.shared.applicationState == .background ? " [while away]" : ""
        lines.append("\(f.string(from: Date()))\(away) \(text)")
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    func clear() {
        lines = []
        log("Cleared")
    }

    private func state(_ p: MPMusicPlayerController) -> String {
        switch p.playbackState {
        case .playing: return "playing"
        case .paused: return "paused"
        case .stopped: return "stopped"
        case .interrupted: return "interrupted"
        case .seekingForward, .seekingBackward: return "seeking"
        @unknown default: return "unknown"
        }
    }

    private func describe(_ p: MPMusicPlayerController) -> String {
        let item = p.nowPlayingItem
        let index = p.indexOfNowPlayingItem
        let place = index == NSNotFound ? "no position" : "#\(index + 1)"
        let t = p.currentPlaybackTime
        return "\(place) \(item?.title ?? "no title") id=\(item?.playbackStoreID ?? "none") at \(t.isFinite ? Int(t) : 0)s, \(state(p))"
    }

    private func changed(_ p: MPMusicPlayerController, _ what: String) {
        guard let player, p === player else { return }
        nowPlaying = p.nowPlayingItem?.title ?? "Nothing"
        log("\(what): \(describe(p))")
    }

    func start(_ which: PlayerKind) async {
        guard !busy else { return }
        guard !songs.isEmpty else { log("No songs inside this build"); return }
        busy = true
        defer { busy = false }
        log("--- \(which.rawValue) ---")

        let allowed = await withCheckedContinuation { (c: CheckedContinuation<MPMediaLibraryAuthorizationStatus, Never>) in
            MPMediaLibrary.requestAuthorization { c.resume(returning: $0) }
        }
        guard allowed == .authorized else {
            log("FAILED: no permission for Apple Music (status \(allowed.rawValue)). Turn it on in Settings, then Aura Test.")
            return
        }
        log("Permission: OK")

        player?.stop()
        kind = which
        guard let p = player else { return }
        p.repeatMode = .none
        p.shuffleMode = .off
        p.setQueue(with: MPMusicPlayerStoreQueueDescriptor(storeIDs: songs.map(\.id)))
        let error = await withCheckedContinuation { (c: CheckedContinuation<Error?, Never>) in
            p.prepareToPlay { c.resume(returning: $0) }
        }
        if let error {
            let e = error as NSError
            log("FAILED to load the songs: \(e.domain) \(e.code) \(e.localizedDescription)")
            return
        }
        log("Songs loaded: OK")
        p.play()
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        log("3 s after play: \(describe(p))")
    }

    func skip() {
        guard let player else { log("Start a test first"); return }
        log("Skip tapped in the app")
        player.skipToNextItem()
    }

    func left() {
        guard let player, leftAt == nil else { return }
        leftAt = Date()
        leftIndex = player.indexOfNowPlayingItem
        leftTime = player.currentPlaybackTime
        log("Left the app: \(describe(player))")
    }

    func cameBack() {
        guard let player, let since = leftAt else { return }
        leftAt = nil
        let away = Date().timeIntervalSince(since)
        log("Back after \(Int(away))s: \(describe(player))")
        // Further along than the clock allows means something was skipped while the app couldn't watch.
        let index = player.indexOfNowPlayingItem
        guard leftIndex != NSNotFound, index != NSNotFound, songs.indices.contains(leftIndex), songs.indices.contains(index), index > leftIndex else { return }
        let between = songs[leftIndex..<index].map(\.seconds).reduce(0, +)
        let needed = between - leftTime + player.currentPlaybackTime
        log("Moved \(index - leftIndex) songs: \(Int(needed))s of music in \(Int(away))s, so \(needed > away + 8 ? "skips happened" : "no skip is certain")")
    }
}

struct ContentView: View {
    @StateObject private var t = Tester()
    @Environment(\.scenePhase) private var phase
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Aura Test").font(.largeTitle.bold())
                ForEach(Array(t.songs.enumerated()), id: \.offset) { i, s in
                    VStack(alignment: .leading) {
                        Text("\(i + 1). \(s.title)").font(.headline)
                        Text(s.artist).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                big("Test 1: play through the Music app") { Task { await t.start(.system) } }
                big("Test 2: play inside Aura") { Task { await t.start(.own) } }
                HStack {
                    Button("Skip") { t.skip() }
                    Spacer()
                    Button(copied ? "Copied" : "Copy results") {
                        UIPasteboard.general.string = t.lines.joined(separator: "\n")
                        copied = true
                    }
                    Spacer()
                    Button("Clear") { t.clear() }
                }
                .buttonStyle(.bordered)
                Text("Now playing: \(t.nowPlaying)").font(.headline)
                Text(t.lines.reversed().joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .preferredColorScheme(.dark)
        .onChange(of: phase) { now in
            copied = false
            if now == .background { t.left() }
            if now == .active { t.cameBack() }
        }
    }

    private func big(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
        }
        .buttonStyle(.borderedProminent)
        .tint(.purple)
        .disabled(t.busy)
    }
}

struct AuraTestApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

AuraTestApp.main()
