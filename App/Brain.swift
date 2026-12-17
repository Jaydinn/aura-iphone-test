import Foundation
import JavaScriptCore
import SQLite3

// Runs Aura's engine (brain.js) on its own queue, so it keeps going while the screens sleep.
// Gives it the few things it needs from the phone: storage, the network, timers.
final class Brain {
    private let queue = DispatchQueue(label: "aura.brain", qos: .userInitiated)
    private var js: JSContext!
    private let db = Database()
    private var replies: [Int: (Int, String) -> Void] = [:]
    private var seq = 0
    private let net = URLSession(configuration: .ephemeral)

    var onPlay: ((String) -> Void)?     // a command for the player (called on main)
    var onScreen: ((String) -> Void)?   // news for the screens (called on main)

    func start(script: String, dbFile: String, config: String, country: String) {
        queue.async { [self] in
            js = JSContext()
            js.exceptionHandler = { _, e in Log.add("js error \(e?.toString() ?? "?") \(e?.objectForKeyedSubscript("stack")?.toString() ?? "")") }
            func give(_ name: String, _ f: Any) { js.setObject(f, forKeyedSubscript: name as NSString) }
            give("__log", { (s: String) in Log.add(s) } as @convention(block) (String) -> Void)
            give("__timer", { [weak self] (id: Int, ms: Double) in
                self?.queue.asyncAfter(deadline: .now() + .milliseconds(Int(max(0, min(ms, 1e9))))) { self?.call("__fire", [id]) }
            } as @convention(block) (Int, Double) -> Void)
            give("__fetch", { [weak self] (id: Int, url: String, opts: String) in self?.fetch(id, url, opts) } as @convention(block) (Int, String, String) -> Void)
            give("__reply", { [weak self] (id: Int, code: Int, body: String) in self?.replies.removeValue(forKey: id)?(code, body) } as @convention(block) (Int, Int, String) -> Void)
            give("__ui", { [weak self] (s: String) in DispatchQueue.main.async { self?.onScreen?(s) } } as @convention(block) (String) -> Void)
            give("__play", { [weak self] (s: String) in DispatchQueue.main.async { self?.onPlay?(s) } } as @convention(block) (String) -> Void)
            give("__dbOpen", { [db] (f: String) -> String in db.open(f) } as @convention(block) (String) -> String)
            give("__dbExec", { [db] (s: String) -> String in db.exec(s) } as @convention(block) (String) -> String)
            give("__dbQuery", { [db] (s: String, a: String) -> String in db.query(s, a) } as @convention(block) (String, String) -> String)
            give("__dbFile", dbFile)
            give("__country", country)
            js.evaluateScript("globalThis.__config = \(config)")
            js.evaluateScript(script)
        }
    }

    private func call(_ name: String, _ args: [Any]) {
        _ = js?.objectForKeyedSubscript(name)?.call(withArguments: args)
    }
    func ask(_ method: String, _ path: String, _ body: String?, _ done: @escaping (Int, String) -> Void) {
        queue.async { [self] in
            seq += 1
            replies[seq] = { code, text in DispatchQueue.main.async { done(code, text) } }
            call("__call", [seq, method, path, body ?? NSNull()])
        }
    }
    func player(_ event: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: event), let s = String(data: d, encoding: .utf8) else { return }
        queue.async { self.call("__player", [s]) }
    }
    func active(_ on: Bool) { queue.async { self.call("__active", [on]) } }

    private func fetch(_ id: Int, _ url: String, _ optsText: String) {
        let opts = (try? JSONSerialization.jsonObject(with: Data(optsText.utf8))) as? [String: Any] ?? [:]
        guard let u = URL(string: url) else { call("__fetched", [id, 0, "", "Bad address"]); return }
        var r = URLRequest(url: u, timeoutInterval: opts["timeout"] as? Double ?? 15)
        r.httpMethod = opts["method"] as? String ?? "GET"
        for (k, v) in opts["headers"] as? [String: Any] ?? [:] { r.setValue("\(v)", forHTTPHeaderField: k) }
        if let b = opts["body"] as? String { r.httpBody = Data(b.utf8) }
        net.dataTask(with: r) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let problem: Any = error.map { $0.localizedDescription as Any } ?? NSNull()
            self?.queue.async { self?.call("__fetched", [id, status, text, problem]) }
        }.resume()
    }
}

// SQLite for the engine. Answers are JSON text, which is far quicker than handing rows over one value at a time.
final class Database {
    private var db: OpaquePointer?
    private var ready: [String: OpaquePointer] = [:]
    private static let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func fail() -> String {
        let m = db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database"
        let d = try? JSONSerialization.data(withJSONObject: ["error": m])
        return d.map { String(decoding: $0, as: UTF8.self) } ?? "{\"error\":\"database\"}"
    }
    func open(_ file: String) -> String { sqlite3_open(file, &db) == SQLITE_OK ? "{\"rows\":[]}" : fail() }
    func exec(_ sql: String) -> String { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK ? "{\"rows\":[]}" : fail() }

    func query(_ sql: String, _ argText: String) -> String {
        var st = ready[sql]
        if st == nil {
            if ready.count > 200 { ready.values.forEach { sqlite3_finalize($0) }; ready.removeAll() }
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, st != nil else { return fail() }
            ready[sql] = st
        }
        defer { sqlite3_reset(st); sqlite3_clear_bindings(st) }
        let args = (try? JSONSerialization.jsonObject(with: Data(argText.utf8))) as? [Any] ?? []
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            let rc: Int32
            if a is NSNull { rc = sqlite3_bind_null(st, n) }
            else if let s = a as? String { rc = sqlite3_bind_text(st, n, s, -1, Self.copy) }
            else if let x = a as? NSNumber { rc = sqlite3_bind_double(st, n, x.doubleValue) }
            else { return "{\"error\":\"can't store that value\"}" }
            if rc != SQLITE_OK { return fail() }
        }
        var out = Array("{\"rows\":[".utf8)
        var names: [[UInt8]] = []
        var first = true
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { return fail() }
            if names.isEmpty {
                for c in 0..<sqlite3_column_count(st) {
                    var b: [UInt8] = []
                    Self.quote(UnsafeBufferPointer(start: UnsafeRawPointer(sqlite3_column_name(st, c)!).assumingMemoryBound(to: UInt8.self), count: strlen(sqlite3_column_name(st, c)!)), into: &b)
                    b.append(58)
                    names.append(b)
                }
            }
            if !first { out.append(44) }
            first = false
            out.append(123)
            for c in names.indices {
                if c > 0 { out.append(44) }
                out += names[c]
                let k = Int32(c)
                switch sqlite3_column_type(st, k) {
                case SQLITE_INTEGER: out += Array(String(sqlite3_column_int64(st, k)).utf8)
                case SQLITE_FLOAT:
                    let d = sqlite3_column_double(st, k)
                    out += Array((d.isFinite ? "\(d)" : "null").utf8)
                case SQLITE_TEXT:
                    let p = sqlite3_column_text(st, k)
                    Self.quote(UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(st, k))), into: &out)
                default: out += Array("null".utf8)
                }
            }
            out.append(125)
        }
        out += Array("]}".utf8)
        return String(decoding: out, as: UTF8.self)
    }

    private static let hex = Array("0123456789abcdef".utf8)
    private static func quote(_ s: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        out.append(34)
        for b in s {
            switch b {
            case 34, 92: out.append(92); out.append(b)
            case 0..<32: out += [92, 117, 48, 48, hex[Int(b >> 4)], hex[Int(b & 15)]]
            default: out.append(b)
            }
        }
        out.append(34)
    }
}

// A short log kept on the phone, for when something goes wrong away from the computer.
enum Log {
    private static let queue = DispatchQueue(label: "aura.log")
    private static var lines: [String] = []
    static let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("log.txt")
    static func add(_ s: String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard)) \(s.prefix(600))"
        NSLog("aura %@", line)
        queue.async {
            lines.append(line)
            if lines.count > 500 { lines.removeFirst(100) }
            try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }
    static func text() -> String { queue.sync { lines.joined(separator: "\n") } }
}
