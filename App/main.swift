import UIKit
import WebKit
import AVFoundation

// Aura on the iPhone. The screens are Aura's own web page, shown from inside the app (aura://app); Brain runs the engine
// and AppleMusic plays the songs.

final class Screens: UIViewController, WKScriptMessageHandlerWithReply, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate {
    private let brain: Brain
    private var web: WKWebView!
    private var waiting = Set<ObjectIdentifier>()
    private let files = Bundle.main.url(forResource: "web", withExtension: nil)!
    private let net: URLSession = {
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: c)
    }()

    init(brain: Brain) { self.brain = brain; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 5/255, green: 5/255, blue: 7/255, alpha: 1)
        let c = WKWebViewConfiguration()
        c.setURLSchemeHandler(self, forURLScheme: "aura")
        c.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "aura")
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        fullRate(c.preferences)
        web = WKWebView(frame: view.bounds, configuration: c)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
        if #available(iOS 16.4, *) { web.isInspectable = true }
        view.addSubview(web)
        brain.onScreen = { [weak self] json in
            self?.web.callAsyncJavaScript("window.auraEvent && window.auraEvent(JSON.parse(x))", arguments: ["x": json], in: nil, in: .page, completionHandler: nil)
        }
        load()
    }
    // WebKit holds pages to 60 frames a second even on a 120 Hz screen, and only Safari gets a switch for it. Aura isn't
    // going to the App Store, so it flips WebKit's own internal switch when it's there (and carries on at 60 when not).
    private func fullRate(_ prefs: WKPreferences) {
        let list = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        guard WKPreferences.responds(to: list), prefs.responds(to: set),
              let features = WKPreferences.perform(list)?.takeUnretainedValue() as? [NSObject] else { Log.add("120 Hz: not offered"); return }
        for f in features where f.responds(to: NSSelectorFromString("key")) && (f.value(forKey: "key") as? String) == "PreferPageRenderingUpdatesNear60FPSEnabled" {
            typealias Set = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
            unsafeBitCast(prefs.method(for: set), to: Set.self)(prefs, set, false, f)
            Log.add("120 Hz: on")
            return
        }
        Log.add("120 Hz: switch not found")
    }
    private func load() { web.load(URLRequest(url: URL(string: "aura://app/index.html")!)) }

    // iOS may drop the screens to save memory while music plays. Bring them back; the engine still knows what's on.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { Log.add("screens reloaded"); load() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = action.request.url, u.scheme != "aura", u.scheme != "about" else { decisionHandler(.allow); return }
        if action.navigationType == .linkActivated, u.scheme == "https" { UIApplication.shared.open(u) }
        decisionHandler(.cancel)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url, u.scheme == "https" { UIApplication.shared.open(u) }
        return nil
    }

    // Questions from the screens to the engine.
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard let m = message.body as? [String: Any], let method = m["method"] as? String, let path = m["path"] as? String else { replyHandler(nil, "bad message"); return }
        if path == "/native/log" { replyHandler(["status": 200, "body": String(decoding: (try? JSONSerialization.data(withJSONObject: ["text": Log.text()])) ?? Data(), as: UTF8.self)], nil); return }
        brain.ask(method, path, m["body"] as? String) { code, text in replyHandler(["status": code, "body": text], nil) }
    }

    // Aura's files, plus covers and preview sound fetched on the page's behalf.
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        waiting.insert(ObjectIdentifier(task))
        guard let url = task.request.url else { answer(task, 400, "text/plain", Data()); return }
        if url.path.hasPrefix("/api/preview/") {
            brain.ask("GET", "/native/preview?id=\(url.lastPathComponent)", nil) { [weak self] _, text in
                let j = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
                self?.relay(task, j?["url"] as? String)
            }
        } else if url.path == "/api/img" {
            relay(task, URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "u" }?.value)
        } else {
            let file = files.appendingPathComponent(url.path == "/" ? "index.html" : url.path).standardizedFileURL
            guard file.path.hasPrefix(files.standardizedFileURL.path), let data = try? Data(contentsOf: file) else { answer(task, 404, "text/plain", Data()); return }
            let types = ["html": "text/html", "js": "text/javascript", "css": "text/css", "svg": "image/svg+xml", "png": "image/png", "webmanifest": "application/manifest+json"]
            answer(task, 200, types[file.pathExtension] ?? "application/octet-stream", data)
        }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { waiting.remove(ObjectIdentifier(task)) }

    private func relay(_ task: WKURLSchemeTask, _ address: String?) {
        guard let address, let u = URL(string: address), u.scheme == "https", let host = u.host,
              host.hasSuffix(".dzcdn.net") || host == "deezer.com" || host.hasSuffix(".deezer.com") else { answer(task, 404, "text/plain", Data()); return }
        net.dataTask(with: u) { data, response, _ in
            DispatchQueue.main.async {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 502
                self.answer(task, code, response?.mimeType ?? "application/octet-stream", data ?? Data())
            }
        }.resume()
    }
    private func answer(_ task: WKURLSchemeTask, _ code: Int, _ type: String, _ data: Data) {
        guard waiting.remove(ObjectIdentifier(task)) != nil, let url = task.request.url else { return }
        let text = type.hasPrefix("text/") ? type + "; charset=utf-8" : type
        task.didReceive(HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": text, "Content-Length": "\(data.count)", "Cache-Control": "no-cache", "Access-Control-Allow-Origin": "*"])!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        #if targetEnvironment(simulator)
        if let script = ProcessInfo.processInfo.environment["AURA_SMOKE"] {
            web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { r in
                switch r { case .success(let v): Log.add("SMOKE \(v)"); case .failure(let e): Log.add("SMOKE FAILED \(e)") }
            }
        }
        #endif
    }
}

#if targetEnvironment(simulator)
// For checking the lock screen video without a phone: render one from a made-up cover and save a few of its frames.
func lockArtSample() {
    let cover = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).image { r in
        let c = r.cgContext
        let g = CGGradient(colorsSpace: nil, colors: [UIColor(red: 0.95, green: 0.3, blue: 0.45, alpha: 1).cgColor,
                                                      UIColor(red: 0.25, green: 0.15, blue: 0.6, alpha: 1).cgColor] as CFArray, locations: nil)!
        c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 600, y: 600), options: [])
        UIColor(red: 1, green: 0.85, blue: 0.3, alpha: 1).setFill()
        c.fillEllipse(in: CGRect(x: 170, y: 150, width: 260, height: 260))
        ("SAMPLE" as NSString).draw(at: CGPoint(x: 40, y: 500), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 60), .foregroundColor: UIColor.white])
    }
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let file = docs.appendingPathComponent("lockart.mov")
    let started = Date()
    do { try Loop.make(cover, bpm: 120, energy: 0.8, to: file) } catch { Log.add("LOCKART FAILED \(error)"); return }
    Log.add(String(format: "LOCKART rendered in %.1f s", Date().timeIntervalSince(started)))
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: file))
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    for (i, t) in [0.0, 0.1, 2.05, 7.95].enumerated() {
        if let img = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil),
           let png = UIImage(cgImage: img).pngData() { try? png.write(to: docs.appendingPathComponent("lockart-\(i).png")) }
    }
    Log.add("LOCKART frames saved")
}
#endif

final class AppDelegate: UIResponder, UIApplicationDelegate {
    let brain = Brain()
    private var music: MusicPlayer!

    func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let fm = FileManager.default
        let home = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? fm.createDirectory(at: home, withIntermediateDirectories: true)
        let db = home.appendingPathComponent("aura.db")
        // The first time, start from the taste the computer put in this build. After that, the phone's own data stays.
        if !fm.fileExists(atPath: db.path), let seed = Bundle.main.url(forResource: "seed", withExtension: "db") {
            do { try fm.copyItem(at: seed, to: db) } catch { Log.add("seed: \(error)") }
        }
        func text(_ n: String, _ e: String) -> String? { Bundle.main.url(forResource: n, withExtension: e).flatMap { try? String(contentsOf: $0, encoding: .utf8) } }

        #if targetEnvironment(simulator)
        music = PretendMusic()
        if ProcessInfo.processInfo.environment["AURA_LOCKART"] != nil { DispatchQueue.global().async { lockArtSample() } }
        #else
        music = AppleMusic()
        #endif
        brain.onPlay = { [weak self] in self?.music.run($0) }
        music.report = { [weak self] in self?.brain.player($0) }
        brain.start(script: text("brain", "js") ?? "", dbFile: db.path, config: text("config", "json") ?? "{}", country: Locale.current.region?.identifier ?? "")

        return true
    }
    func application(_ app: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Aura", sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var brain: Brain { (UIApplication.shared.delegate as! AppDelegate).brain }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        window = UIWindow(windowScene: scene)
        window?.rootViewController = Screens(brain: brain)
        window?.overrideUserInterfaceStyle = .dark
        window?.makeKeyAndVisible()
    }
    func sceneDidBecomeActive(_ scene: UIScene) { brain.active(true) }
    func sceneDidEnterBackground(_ scene: UIScene) { brain.active(false) }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
