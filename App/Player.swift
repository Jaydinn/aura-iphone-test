import Foundation
import MediaPlayer

// Plays what the engine says, through Apple Music, and reports back what really happened.
protocol MusicPlayer: AnyObject {
    var report: (([String: Any]) -> Void)? { get set }
    func run(_ command: String)
}

struct Command: Decodable {
    let cmd: String
    var ids: [String]?
    var to: Double?
    var title: String?, artist: String?, cover: String?
    var bpm: Double?, energy: Double?
    var on: Bool?
}

final class AppleMusic: MusicPlayer {
    var report: (([String: Any]) -> Void)?
    private let player = MPMusicPlayerController.applicationQueuePlayer
    private var queued: [String] = []          // what Apple Music has, in order
    private var wanted: [String]?              // the newest list waiting its turn
    private var editing = false
    private var turn = 0
    private var ticker: Timer?
    private let lock = LockArt()

    init() {
        player.beginGeneratingPlaybackNotifications()
        for n in [Notification.Name.MPMusicPlayerControllerNowPlayingItemDidChange, .MPMusicPlayerControllerPlaybackStateDidChange] {
            NotificationCenter.default.addObserver(forName: n, object: player, queue: .main) { [weak self] _ in self?.tell() }
        }
    }

    private func tell() {
        let playing = player.playbackState == .playing
        let t = player.currentPlaybackTime
        let item = player.nowPlayingItem
        report?(["id": item?.playbackStoreID ?? "", "pos": t.isFinite ? max(0, t) : 0, "dur": item?.playbackDuration ?? 0,
                 "state": playing ? "playing" : player.playbackState == .stopped ? "stopped" : "paused"])
        if let id = item?.playbackStoreID, !id.isEmpty {
            lock.playing(id, duration: item?.playbackDuration ?? 0, elapsed: t.isFinite ? max(0, t) : 0, playing: playing)
        }
        if playing, ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tell() }
        } else if !playing { ticker?.invalidate(); ticker = nil }
    }
    private func fail(_ message: String) { Log.add("player: \(message)"); report?(["error": message]) }

    func run(_ text: String) {
        guard let c = try? JSONDecoder().decode(Command.self, from: Data(text.utf8)) else { return }
        switch c.cmd {
        case "set": allowed { self.set(c.ids ?? []) }
        case "next":
            let now = player.nowPlayingItem?.playbackStoreID
            if let want = c.ids?.first, let i = queued.firstIndex(where: { $0 == now }), i + 1 < queued.count, queued[i + 1] == want, !editing {
                player.skipToNextItem()
                if player.playbackState != .playing { player.play() }
            } else { set(c.ids ?? []) }
        case "upcoming": wanted = c.ids; edit()
        case "play": player.play()
        case "pause": player.pause()
        case "seek": if let t = c.to { player.currentPlaybackTime = t; tell(); lock.seeked(t) }
        case "art": art(c, lock)
        case "lockart": lock.enabled = c.on ?? false
        default: break
        }
    }

    private func allowed(_ then: @escaping () -> Void) {
        MPMediaLibrary.requestAuthorization { s in
            DispatchQueue.main.async {
                if s == .authorized { then() } else { self.fail("turn on Apple Music for Aura in the iPhone's Settings") }
            }
        }
    }

    private func set(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        turn += 1
        let mine = turn
        wanted = nil
        queued = ids
        player.repeatMode = .none
        player.shuffleMode = .off
        player.setQueue(with: MPMusicPlayerStoreQueueDescriptor(storeIDs: ids))
        player.prepareToPlay { error in
            DispatchQueue.main.async {
                guard mine == self.turn else { return }
                if let error { self.fail(error.localizedDescription) } else { self.player.play() }
            }
        }
    }

    // Swap everything after the current song for the engine's latest picks, without touching what's playing.
    private func edit() {
        guard !editing, let ids = wanted, let now = player.nowPlayingItem?.playbackStoreID else { return }
        editing = true
        wanted = nil
        let mine = turn
        player.perform(queueTransaction: { q in
            guard let i = q.items.firstIndex(where: { $0.playbackStoreID == now }) else { return }
            for old in q.items[(i + 1)...].reversed() { q.remove(old) }
            q.insert(MPMusicPlayerStoreQueueDescriptor(storeIDs: ids), after: q.items[i])
        }, completionHandler: { q, error in
            DispatchQueue.main.async {
                self.editing = false
                if let error { Log.add("queue change failed: \(error.localizedDescription)") }
                if mine == self.turn { self.queued = q.items.map(\.playbackStoreID) }
                self.edit()
            }
        })
    }
}

// What the engine says about the song it put on, for the lock screen.
func art(_ c: Command, _ lock: LockArt) {
    guard let id = c.ids?.first else { return }
    lock.want(id, ArtInfo(title: c.title ?? "", artist: c.artist ?? "", cover: c.cover.flatMap(URL.init(string:)),
                          bpm: c.bpm ?? 0, energy: c.energy ?? 0.5))
}

#if targetEnvironment(simulator)
// The simulator has no Apple Music, so this stands in for it when checking the rest of the app.
final class PretendMusic: MusicPlayer {
    var report: (([String: Any]) -> Void)?
    private var ids: [String] = [], at = 0, pos = 0.0, playing = false
    private let length = 12.0
    init() {
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.playing else { return }
            self.pos += 0.5
            if self.pos >= self.length { self.step() } else { self.tell() }
        }
    }
    private func step() {
        if at + 1 < ids.count { at += 1; pos = 0 } else { playing = false; pos = length }
        tell()
    }
    private func tell() { report?(["id": ids.indices.contains(at) ? ids[at] : "", "pos": pos, "dur": length, "state": playing ? "playing" : "paused"]) }
    func run(_ text: String) {
        Log.add("pretend \(text)")
        guard let c = try? JSONDecoder().decode(Command.self, from: Data(text.utf8)) else { return }
        switch c.cmd {
        case "set": ids = c.ids ?? []; at = 0; pos = 0; playing = true
        case "next": step(); return
        case "upcoming": ids = Array(ids.prefix(at + 1)) + (c.ids ?? [])
        case "play": playing = true
        case "pause": playing = false
        case "seek": pos = c.to ?? pos
        default: break
        }
        tell()
    }
}
#endif
