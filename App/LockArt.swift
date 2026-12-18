import UIKit
import MediaPlayer
import AVFoundation
import CoreImage

// The lock screen's moving cover. iOS 26 lets an app give Now Playing a short looping video, which the lock screen shows
// full screen behind the clock. Aura makes one per song on the phone: the cover with its colored glow and the wave ring,
// pulsing at the song's measured tempo. Nothing leaves the phone; the cover comes from the same address the app shows.

struct ArtInfo { let title: String; let artist: String; let cover: URL?; let bpm: Double; let energy: Double }

final class LockArt {
    var enabled = false { didSet { if enabled != oldValue { enabled ? republish() : clear() } } }
    private var info: [String: ArtInfo] = [:], order: [String] = []
    private var pictures: [String: Task<UIImage?, Never>] = [:], images: [String: UIImage] = [:]
    private var videos: [String: Task<URL?, Never>] = [:]
    private var now: (id: String, duration: Double, elapsed: Double, playing: Bool)?
    private var published: String?
    private static let renders = DispatchQueue(label: "aura.lockart", qos: .utility)
    static let folder: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lockart", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() {
        if #available(iOS 26.0, *) { Log.add("lock screen video: \(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)") }
        else { Log.add("lock screen video: needs iOS 26") }
    }

    // The engine says what's on (called on main). Start on the picture and the video right away.
    func want(_ id: String, _ a: ArtInfo) {
        if info[id] == nil { order.append(id) }
        info[id] = a
        while order.count > 6 { let old = order.removeFirst(); info[old] = nil; pictures[old] = nil; images[old] = nil; videos[old] = nil }
        guard enabled else { return }
        let pic = picture(id)
        if #available(iOS 26.0, *) { _ = video(id) }
        Task { @MainActor in
            guard let img = await pic.value else { return }
            self.images[id] = img
            if self.now?.id == id { self.published = nil; self.republish() }
        }
    }

    // Apple Music says what's playing (called on main). Only the song changing or pausing needs a new publish.
    func playing(_ id: String, duration: Double, elapsed: Double, playing: Bool) {
        let changed = now?.id != id || now?.playing != playing
        now = (id, duration, elapsed, playing)
        if changed { published = nil }
        republish()
    }
    func seeked(_ elapsed: Double) { if let n = now { now = (n.id, n.duration, elapsed, n.playing); published = nil; republish() } }

    private func republish() {
        guard enabled, let n = now, let a = info[n.id] else { return }
        let key = "\(n.id) \(n.playing)"
        guard published != key else { return }
        published = key
        var np: [String: Any] = [
            MPMediaItemPropertyTitle: a.title, MPMediaItemPropertyArtist: a.artist,
            MPMediaItemPropertyPlaybackDuration: n.duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: n.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: n.playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let img = images[n.id] {
            np[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        if #available(iOS 26.0, *) {
            let keys = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
            let art = animated(n.id)
            for k in [MPNowPlayingInfoProperty3x4AnimatedArtwork, MPNowPlayingInfoProperty1x1AnimatedArtwork] where keys.contains(k) {
                np[k] = k == MPNowPlayingInfoProperty3x4AnimatedArtwork ? art.tall : art.square
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = np
    }
    private func clear() { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; published = nil }

    private func picture(_ id: String) -> Task<UIImage?, Never> {
        if let t = pictures[id] { return t }
        let url = info[id]?.cover
        let t = Task<UIImage?, Never> {
            guard let url, let (d, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return UIImage(data: d)
        }
        pictures[id] = t
        return t
    }

    @available(iOS 26.0, *)
    private func video(_ id: String) -> Task<URL?, Never> {
        if let t = videos[id] { return t }
        let pic = picture(id), a = info[id]
        let file = Self.folder.appendingPathComponent("\(id)-v2.mov")
        let t = Task<URL?, Never> {
            if FileManager.default.fileExists(atPath: file.path) { return file }
            guard let img = await pic.value, let a else { return nil }
            return await withCheckedContinuation { (c: CheckedContinuation<URL?, Never>) in
                Self.renders.async {
                    let started = Date()
                    do {
                        try Loop.make(img, bpm: a.bpm, energy: a.energy, to: file)
                        Log.add(String(format: "lock screen video ready in %.1f s", Date().timeIntervalSince(started)))
                        Self.tidy()
                        c.resume(returning: file)
                    } catch { Log.add("lock screen video failed: \(error.localizedDescription)"); c.resume(returning: nil) }
                }
            }
        }
        videos[id] = t
        return t
    }

    @available(iOS 26.0, *)
    private func animated(_ id: String) -> (tall: MPMediaItemAnimatedArtwork, square: MPMediaItemAnimatedArtwork) {
        let pic = picture(id), vid = video(id)
        func make(_ name: String, square: Bool) -> MPMediaItemAnimatedArtwork {
            MPMediaItemAnimatedArtwork(artworkID: "aura-\(id)-\(name)", previewImageRequestHandler: { _ in await pic.value },
                                       videoAssetFileURLRequestHandler: { _ in square ? nil : await vid.value })
        }
        return (make("tall", square: false), make("square", square: true))
    }

    // Keep the newest 16 videos (a Motion JPEG one can be several MB).
    private static func tidy() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let old = files.sorted { (a, b) in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }.dropFirst(16)
        for f in old { try? fm.removeItem(at: f) }
    }
}

// Draws Aura's player look into a 6-second 3:4 loop. Everything moves on whole cycles of the loop, so it repeats seamlessly.
enum Loop {
    static let width = 900, height = 1200, fps = 30, seconds = 6.0

    // H.264 first (small files). iOS may refuse the hardware encoder while Aura is in the background, and the simulator's
    // is very slow, so if it fails or stalls the loop is written as Motion JPEG instead, which the processor does itself.
    static func make(_ cover: UIImage, bpm: Double, energy: Double, to file: URL) throws {
        let scene = Scene(cover, bpm: bpm, energy: energy)
        do { try write(scene, to: file, jpeg: false) }
        catch {
            Log.add("lock screen video: H.264 didn't work (\(error.localizedDescription)), using Motion JPEG")
            try write(scene, to: file, jpeg: true)
        }
    }

    private static func write(_ scene: Scene, to file: URL, jpeg: Bool) throws {
        let tmp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: jpeg ? [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.62],
        ] : [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000, AVVideoExpectedSourceFrameRateKey: fps],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "Aura", code: 1) }
        writer.startSession(atSourceTime: .zero)
        let frames = Int(seconds) * fps
        let began = Date()
        var drawing = 0.0, waiting = 0.0
        for f in 0..<frames {
            if f > 0 && f % 90 == 0 { Log.add(String(format: "lock screen video%@: %d frames, %.1f s drawing, %.1f s waiting on the encoder", jpeg ? " (JPEG)" : "", f, drawing, waiting)) }
            let w0 = Date()
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.002)
                if Date().timeIntervalSince(w0) > 8 || writer.status == .failed { writer.cancelWriting(); throw writer.error ??  NSError(domain: "Aura", code: 6, userInfo: [NSLocalizedDescriptionKey: "the video encoder stopped"]) }
            }
            waiting += Date().timeIntervalSince(w0)
            let d0 = Date()
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? NSError(domain: "Aura", code: 2) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let pb = buffer else { throw NSError(domain: "Aura", code: 3) }
            CVPixelBufferLockBaseAddress(pb, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                scene.draw(ctx, at: Double(f) / Double(fps))
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            drawing += Date().timeIntervalSince(d0)
            if !adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps))) {
                throw writer.error ?? NSError(domain: "Aura", code: 4)
            }
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? NSError(domain: "Aura", code: 5) }
        Log.add(String(format: "lock screen video%@ written in %.1f s, %d KB", jpeg ? " (JPEG)" : "", Date().timeIntervalSince(began),
                       ((try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0) / 1024))
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: tmp, to: file)
    }

    final class Scene {
        let W = CGFloat(Loop.width), H = CGFloat(Loop.height)
        let backdrop: CGImage?, card: CGImage?, colors: [CGColor]
        // Everything soft (the blurred cover, the lights, the halo) is drawn at a quarter size and scaled up: it's blurry
        // anyway, and it's most of the pixels.
        static let shrink: CGFloat = 4
        let soft: CGContext?
        let side: CGFloat, center: CGPoint, radius: CGFloat, pad: CGFloat
        let beats: Double, strength: Double
        var edge: [(p: CGPoint, n: CGPoint, u: Double)] = []

        init(_ cover: UIImage, bpm: Double, energy: Double) {
            // The lock screen fills the phone's height, so only the middle ~60% of the width shows. Keep the art in there,
            // between the clock above and the controls below.
            side = W * 0.44
            center = CGPoint(x: W / 2, y: H * 0.47)        // Core Graphics counts up from the bottom
            radius = side * 0.075
            pad = side * 0.18
            beats = bpm > 40 ? max(4, (bpm * Loop.seconds / 60).rounded()) : 0
            strength = bpm > 40 ? 0.35 + 0.65 * min(1, max(0, energy)) : 0.25
            colors = Scene.palette(cover)
            backdrop = Scene.blurred(cover, width: W * 1.25 / Scene.shrink, height: H * 1.25 / Scene.shrink).flatMap(Scene.solid)
            card = Scene.card(cover, side: side, radius: radius, pad: pad).flatMap(Scene.solid)
            soft = CGContext(data: nil, width: Int(W / Scene.shrink), height: Int(H / Scene.shrink), bitsPerComponent: 8, bytesPerRow: 0,
                             space: Scene.rgb, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            edge = Scene.outline(side: side, radius: radius, count: 260)
        }

        func draw(_ ctx: CGContext, at t: Double) {
            let cycle = t / Loop.seconds * 2 * .pi       // one full turn per loop
            let beat = beats > 0 ? (t * beats / Loop.seconds).truncatingRemainder(dividingBy: 1) : 0
            let pulse = beats > 0 ? exp(-5 * beat) * strength : 0.12 + 0.12 * sin(cycle * 2)
            if let s = soft {
                let k = 1 / Scene.shrink
                s.saveGState()
                s.scaleBy(x: k, y: k)                    // draw in full-size units
                s.setFillColor(CGColor(colorSpace: Scene.rgb, components: [0.06, 0.05, 0.09, 1])!)
                s.fill(CGRect(x: 0, y: 0, width: W, height: H))
                // The cover, blurred huge behind everything, drifting slowly.
                if let bg = backdrop {
                    let dx = CGFloat(sin(cycle)) * W * 0.05, dy = CGFloat(cos(cycle)) * H * 0.03
                    s.setAlpha(0.75)
                    s.draw(bg, in: CGRect(x: -W * 0.125 + dx, y: -H * 0.125 + dy, width: W * 1.25, height: H * 1.25))
                    s.setAlpha(1)
                }
                // Colored lights wandering around the art, like the player's ambient lights.
                for (j, c) in colors.enumerated() {
                    let a = cycle * Double(j % 2 == 0 ? 1 : -1) + Double(j) * 1.57
                    let p = CGPoint(x: center.x + CGFloat(cos(a)) * W * 0.28, y: center.y + CGFloat(sin(a * 2)) * H * 0.16)
                    glow(s, at: p, radius: W * CGFloat(0.42 + 0.1 * pulse), color: c, alpha: 0.30 + 0.25 * pulse)
                }
                // Darken the top and bottom so the clock and the controls stay readable.
                s.drawLinearGradient(Scene.shade, start: CGPoint(x: 0, y: H), end: .zero, options: [])
                // A soft halo right behind the art that swells on the beat.
                glow(s, at: center, radius: side * CGFloat(0.95 + 0.15 * pulse), color: colors[0], alpha: 0.55 + 0.3 * pulse)
                s.restoreGState()
                if let img = s.makeImage() {
                    ctx.interpolationQuality = .medium
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
                }
            }
            ring(ctx, cycle: cycle, pulse: pulse)
            // The cover itself, breathing slightly with the beat.
            if let card {
                let s = CGFloat(1 + 0.02 * pulse), full = (side + pad * 2) * s
                ctx.draw(card, in: CGRect(x: center.x - full / 2, y: center.y - full / 2, width: full, height: full))
            }
        }

        // The wave ring: the outline of the art pushed outward by a moving wave, filled and edged in the song's colors.
        private func ring(_ ctx: CGContext, cycle: Double, pulse: Double) {
            let reach = side * 0.11
            func path(scale: CGFloat, extra: CGFloat) -> CGPath {
                let p = CGMutablePath()
                for (i, e) in edge.enumerated() {
                    let u = e.u * 2 * .pi
                    let wave = 0.5 + 0.5 * sin(u * 3 + cycle * 2) * sin(u * 5 - cycle * 3)
                    let ripple = 0.5 + 0.5 * sin(u * 11 + cycle * 4)
                    let d = 5 + reach * CGFloat(min(1.2, 0.25 + 0.55 * wave + 0.25 * ripple + 0.6 * pulse)) * scale + extra
                    let q = CGPoint(x: center.x + e.p.x + e.n.x * d, y: center.y + e.p.y + e.n.y * d)
                    i == 0 ? p.move(to: q) : p.addLine(to: q)
                }
                p.closeSubpath()
                return p
            }
            let angle = cycle
            let from = CGPoint(x: center.x + CGFloat(cos(angle)) * side, y: center.y + CGFloat(sin(angle)) * side)
            let to = CGPoint(x: center.x - CGFloat(cos(angle)) * side, y: center.y - CGFloat(sin(angle)) * side)
            let fill = CGGradient(colorsSpace: Scene.rgb, colors: (colors + [colors[0]]) as CFArray, locations: nil)!
            func paint(_ p: CGPath, alpha: CGFloat, stroke: CGFloat = 0) {
                ctx.saveGState()
                ctx.addPath(p)
                if stroke > 0 { ctx.setLineWidth(stroke); ctx.setLineJoin(.round); ctx.replacePathWithStrokedPath() }
                ctx.clip()
                ctx.setAlpha(alpha)
                ctx.drawLinearGradient(fill, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                ctx.restoreGState()
            }
            for i in stride(from: 12, through: 3, by: -3) { paint(path(scale: 1 + CGFloat(i) * 0.038, extra: CGFloat(i) * reach * 0.095), alpha: 0.02 + CGFloat(12 - i) * 0.018) }
            let main = path(scale: 1, extra: 0)
            paint(main, alpha: 0.42)
            paint(main, alpha: 1, stroke: 4)
            ctx.saveGState()
            ctx.addPath(main)
            ctx.setStrokeColor(UIColor(white: 1, alpha: 0.42).cgColor)
            ctx.setLineWidth(1.6 + 4 * CGFloat(pulse))
            ctx.strokePath()
            ctx.restoreGState()
        }

        private func glow(_ ctx: CGContext, at p: CGPoint, radius: CGFloat, color: CGColor, alpha: Double) {
            // An eased falloff, so a glow has no visible rim.
            let a = CGFloat(max(0, min(1, alpha)))
            let stops: [(CGFloat, CGFloat)] = [(0, 1), (0.25, 0.8), (0.5, 0.42), (0.75, 0.13), (1, 0)]
            let g = CGGradient(colorsSpace: Scene.rgb, colors: stops.map { color.copy(alpha: a * $0.1)! } as CFArray, locations: stops.map { $0.0 })!
            ctx.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: radius, options: [])
        }

        // Points around the art's rounded square (relative to its center), with outward normals. u runs 0...1 around it.
        static func outline(side: CGFloat, radius r: CGFloat, count: Int) -> [(p: CGPoint, n: CGPoint, u: Double)] {
            let h = side / 2, straight = side - 2 * r, arc = CGFloat.pi / 2 * r
            let total = 4 * (straight + arc)
            var out: [(CGPoint, CGPoint, Double)] = []
            for i in 0..<count {
                var s = total * CGFloat(i) / CGFloat(count)
                for k in 0..<4 {
                    let rot = -CGFloat(k) * .pi / 2   // clockwise, edge after edge
                    func turn(_ v: CGPoint) -> CGPoint { CGPoint(x: v.x * cos(rot) - v.y * sin(rot), y: v.x * sin(rot) + v.y * cos(rot)) }
                    if s <= straight { out.append((turn(CGPoint(x: -h + r + s, y: h)), turn(CGPoint(x: 0, y: 1)), Double(i) / Double(count))); break }
                    s -= straight
                    if s <= arc {
                        let a = CGFloat.pi / 2 - s / r
                        let n = CGPoint(x: cos(a), y: sin(a))
                        out.append((turn(CGPoint(x: h - r + n.x * r, y: h - r + n.y * r)), turn(n), Double(i) / Double(count))); break
                    }
                    s -= arc
                }
            }
            return out.map { (p: $0.0, n: $0.1, u: $0.2) }
        }

        // The cover's strongest colors, brightened for glowing. Falls back to Aura's own purple and pink.
        static func palette(_ image: UIImage) -> [CGColor] {
            let n = 16
            var px = [UInt8](repeating: 0, count: n * n * 4)
            if let cg = image.cgImage, let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .medium
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            }
            var picks: [(h: CGFloat, s: CGFloat, score: CGFloat)] = []
            for i in 0..<(n * n) {
                let c = UIColor(red: CGFloat(px[i * 4]) / 255, green: CGFloat(px[i * 4 + 1]) / 255, blue: CGFloat(px[i * 4 + 2]) / 255, alpha: 1)
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
                c.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
                picks.append((h, s, s * (0.3 + b)))
            }
            var chosen: [CGFloat] = []
            for p in picks.sorted(by: { $0.score > $1.score }) where p.s > 0.18 {
                if chosen.allSatisfy({ min(abs($0 - p.h), 1 - abs($0 - p.h)) > 0.07 }) { chosen.append(p.h) }
                if chosen.count == 4 { break }
            }
            if chosen.isEmpty { chosen = [0.75, 0.9] }
            while chosen.count < 4 { chosen.append((chosen[chosen.count % max(1, chosen.count)] + 0.06).truncatingRemainder(dividingBy: 1)) }
            return chosen.map { h in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
                UIColor(hue: h, saturation: 0.72, brightness: 0.95, alpha: 1).getRed(&r, green: &g, blue: &b, alpha: nil)
                return CGColor(colorSpace: rgb, components: [r, g, b, 1])!
            }
        }

        static let rgb = CGColorSpaceCreateDeviceRGB()
        static let shade = CGGradient(colorsSpace: rgb, colors: [0.55, 0.05, 0.05, 0.7].map { CGColor(colorSpace: rgb, components: [0, 0, 0, $0])! } as CFArray,
                                      locations: [0, 0.3, 0.68, 1])!

        // A plain bitmap copy, so drawing it each frame doesn't redo whatever produced it.
        static func solid(_ image: CGImage) -> CGImage? {
            let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return ctx?.makeImage()
        }

        static func blurred(_ image: UIImage, width: CGFloat, height: CGFloat) -> CGImage? {
            guard let cg = image.cgImage else { return nil }
            let input = CIImage(cgImage: cg)
            let scale = max(width / input.extent.width, height / input.extent.height)
            let sized = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let blur = sized.clampedToExtent().applyingGaussianBlur(sigma: 15)   // drawn at a quarter size, so this is 60 on screen
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5, kCIInputBrightnessKey: -0.18])
            let crop = CGRect(x: (sized.extent.width - width) / 2, y: (sized.extent.height - height) / 2, width: width, height: height)
            return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(blur, from: crop)
        }

        // The cover with rounded corners and a deep shadow, drawn once.
        static func card(_ image: UIImage, side: CGFloat, radius: CGFloat, pad: CGFloat) -> CGImage? {
            let size = CGSize(width: side + pad * 2, height: side + pad * 2)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let out = UIGraphicsImageRenderer(size: size, format: format).image { r in
                let rect = CGRect(x: pad, y: pad, width: side, height: side)
                let shape = UIBezierPath(roundedRect: rect, cornerRadius: radius)
                r.cgContext.setShadow(offset: CGSize(width: 0, height: side * 0.05), blur: side * 0.12, color: UIColor(white: 0, alpha: 0.65).cgColor)
                UIColor.black.setFill()
                shape.fill()
                r.cgContext.setShadow(offset: .zero, blur: 0)
                shape.addClip()
                image.draw(in: rect)
                UIColor(white: 1, alpha: 0.14).setStroke()
                shape.lineWidth = 2
                shape.stroke()
            }
            return out.cgImage
        }
    }
}
