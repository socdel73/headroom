import AppKit
import SwiftUI

let fm = FileManager.default

// Mode auxiliar: s'executa com a root i tot seguit renuncia als privilegis,
// de manera que només pot llegir i esborrar allò que pot l'usuari indicat.
let worker: String? = {
    let a = CommandLine.arguments
    return a.count >= 3 && a[1] == "--worker" ? a[2] : nil
}()
let home: URL = {
    guard let name = worker else { return fm.homeDirectoryForCurrentUser }
    guard let pw = getpwnam(name), pw.pointee.pw_uid >= 501 else { exit(2) }
    let uid = pw.pointee.pw_uid, gid = pw.pointee.pw_gid
    let dir = String(cString: pw.pointee.pw_dir)
    guard dir.hasPrefix("/Users/") else { exit(2) }
    if getuid() == 0 {
        guard initgroups(name, Int32(bitPattern: gid)) == 0, setgid(gid) == 0, setuid(uid) == 0 else { exit(3) }
    }
    guard getuid() == uid, geteuid() == uid, setuid(0) != 0 else { exit(3) }
    return URL(fileURLWithPath: dir)
}()

struct Account: Identifiable, Hashable { let id: String; let uid: uid_t }
func accounts() -> [Account] {
    var r: [Account] = []
    setpwent()
    while let p = getpwent() {
        let dir = String(cString: p.pointee.pw_dir), a = Account(id: String(cString: p.pointee.pw_name), uid: p.pointee.pw_uid)
        if a.uid >= 501, dir.hasPrefix("/Users/"), fm.fileExists(atPath: dir), !r.contains(a) { r.append(a) }
    }
    endpwent()
    return r.sorted { ($0.uid == getuid() ? 0 : 1, $0.uid) < ($1.uid == getuid() ? 0 : 1, $1.uid) }
}
let day: TimeInterval = 86400

struct Item: Identifiable, Sendable, Codable {
    enum Kind: Sendable, Codable { case path(URL), runtime(String), device(String) }
    let id: String, group: String, name: String
    let kind: Kind
    let size: Int64
    let safe: Bool          // marcat per defecte
    let note: String
    var count = 1
    var modified: Date?
}

struct Report: Codable, Sendable {
    var items: [Item], warnings: [String], done: Int, errors: [String]
}

/// Registre d'activitat. Només és a la memòria: no es desa enlloc.
/// El procés auxiliar l'escriu al fitxer de la carpeta compartida, i l'app el llegeix.
struct LogLine: Identifiable, Sendable { let id: Int, date: Date, text: String }
final class Trace: @unchecked Sendable {
    static let shared = Trace()
    private let lock = NSLock()
    private var lines: [LogLine] = [], now: String?, next = 0, version = 0
    var out: Progress?   // només al procés auxiliar
    /// Una sola línia, amb rutes curtes i sense caràcters de control.
    static func tidy(_ s: String) -> String {
        let short = s.replacingOccurrences(of: "/System/Volumes/Data/", with: "/").replacingOccurrences(of: home.path + "/", with: "~/")
        return String(String.UnicodeScalarView(short.unicodeScalars.prefix(1000).map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
    }
    func add(_ s: String) {
        let t = Trace.tidy(s)
        if let out { out.append(t); return }
        lock.lock(); defer { lock.unlock() }
        lines.append(LogLine(id: next, date: Date(), text: t)); next += 1; version += 1
        if lines.count > 2000 { lines.removeFirst(500) }
    }
    func set(_ s: String?) {
        if out != nil { return }
        let t = s.map(Trace.tidy)
        lock.lock(); now = t; version += 1; lock.unlock()
    }
    func clear() { lock.lock(); lines = []; version += 1; lock.unlock() }
    /// nil si no ha canviat res des de la versió indicada.
    func read(since v: Int) -> (lines: [LogLine], now: String?, version: Int)? {
        lock.lock(); defer { lock.unlock() }
        return v == version ? nil : (lines, now, version)
    }
}
func trace(_ s: String) { Trace.shared.add(s) }
func doing(_ s: String?) { Trace.shared.set(s) }

func run(_ args: [String], tool: String, err: FileHandle? = nil) -> (Int32, Data) {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    p.standardOutput = out; p.standardError = err ?? FileHandle.nullDevice
    do { try p.run() } catch { return (-1, Data()) }
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, d)
}

/// Crida simctl directament: passar per xcrun faria sortir l'avís d'instal·lar les eines d'Xcode.
func simctl(_ args: [String]) -> (Int32, Data) {
    let (code, out) = run(["-p"], tool: "/usr/bin/xcode-select")
    let dev = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let exe = dev + "/usr/bin/simctl"
    guard code == 0, dev.hasSuffix("/Contents/Developer"), fm.isExecutableFile(atPath: exe) else { return (-1, Data()) }
    return run(args, tool: exe)
}

func isLink(_ u: URL) -> Bool { (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil }

func device(_ u: URL) -> dev_t? { var s = stat(); return lstat(u.path, &s) == 0 ? s.st_dev : nil }

/// Només s'hi val si cap carpeta del camí és un enllaç i és al disc de l'usuari.
func allowed(_ u: URL, base: URL) -> Bool {
    guard u.path.hasPrefix(base.path + "/"), !u.path.contains("/../"), device(u) == device(base) else { return false }
    var c = u
    while c.path != base.path {
        if isLink(c) { return false }
        c = c.deletingLastPathComponent()
    }
    return true
}

func children(_ u: URL) -> [URL] {
    if isLink(u) { return [] }
    return (try? fm.contentsOfDirectory(atPath: u.path))?.map { u.appendingPathComponent($0) } ?? []
}

/// Mida en disc i data del canvi més recent.
func measure(_ u: URL) -> (Int64, Date, Int) {
    let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .contentModificationDateKey]
    var size: Int64 = 0, newest = Date.distantPast, count = 0
    func add(_ x: URL) {
        count += 1
        guard let v = try? x.resourceValues(forKeys: keys) else { newest = Date(); return }
        size += Int64(v.totalFileAllocatedSize ?? 0)
        newest = max(newest, v.contentModificationDate ?? Date())
    }
    add(u)
    if !isLink(u), let e = fm.enumerator(at: u, includingPropertiesForKeys: Array(keys)) {
        for case let x as URL in e { autoreleasepool { add(x) } }
    }
    return (size, newest, count)
}

let generic: Set<String> = ["com", "org", "net", "app", "apps", "desktop", "helper", "mac", "macos", "agent", "updater", "cache", "caches", "the"]
func words(_ s: String) -> Set<String> {
    Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }).subtracting(generic)
}

struct Running {
    let ids: Set<String>, tokens: Set<String>
    init() {
        let a = worker == nil ? NSWorkspace.shared.runningApplications : []
        ids = Set(a.compactMap { $0.bundleIdentifier?.lowercased() })
        tokens = a.reduce(into: Set<String>()) { $0.formUnion(words($1.bundleIdentifier ?? "")); $0.formUnion(words($1.localizedName ?? "")) }
            .subtracting(["apple"])
    }
    func uses(_ name: String) -> Bool {
        let low = name.lowercased(), parts = low.split(separator: ".")
        if ids.contains(where: { $0 == low || $0.hasPrefix(low + ".") || low.hasPrefix($0 + ".") }) { return true }
        let own = parts.count >= 3 ? words(parts.dropFirst(2).joined(separator: ".")) : []
        return !(own.isEmpty ? words(name) : own).isDisjoint(with: tokens)
    }
    func open(_ id: String) -> Bool { ids.contains(id.lowercased()) }
}

func userDir(_ c: Int32) -> URL? {
    var b = [CChar](repeating: 0, count: 1024)
    guard confstr(c, &b, b.count) > 0 else { return nil }
    return URL(fileURLWithPath: String(cString: b)).resolvingSymlinksInPath()
}

func scan() -> (items: [Item], warnings: [String]) {
    var r: [Item] = [], w: [String] = []
    if let u = worker, run(["-u", u, "-x", "Finder"], tool: "/usr/bin/pgrep").0 == 0 {
        return ([], ["\(u) té la sessió oberta: tanca-la abans de netejar."])
    }
    let live = Running()
    trace("Analitza els fitxers de \(home.lastPathComponent)")
    defer { trace("Anàlisi acabada: \(r.count) elements, fins a \(fmt(r.reduce(0) { $0 + $1.size }))"); doing(nil) }
    func add(_ g: String, _ u: URL, base: URL = home, safe: Bool, note: String = "", name: String? = nil, minAge: Double = 0, showClone: Bool = false) {
        guard allowed(u, base: base) else { return }
        doing("Mesura \(u.path)")
        let (s, d, n) = measure(u)
        if minAge > 0 && Date().timeIntervalSince(d) < minAge * day { return }
        if s < 1_000_000 && g != "Paperera" { return }
        r.append(Item(id: u.path, group: g, name: name ?? u.lastPathComponent, kind: .path(u), size: showClone ? 0 : s, safe: safe, note: note, count: n, modified: d))
    }
    let lib = home.appendingPathComponent("Library")

    let trash = home.appendingPathComponent(".Trash")
    do { for n in try fm.contentsOfDirectory(atPath: trash.path) where n != ".DS_Store" {
        // Un enllaç dins la Paperera s'esborra com a enllaç; mai el seu destí.
        let u = trash.appendingPathComponent(n)
        if isLink(u) { r.append(Item(id: u.path, group: "Paperera", name: n, kind: .path(u), size: 0, safe: false, note: "enllaç")) }
        else { add("Paperera", u, safe: false, note: "irrecuperable") }
    } } catch { w.append("No puc llegir la Paperera: dona «Accés complet al disc» a Headroom.") }

    for u in children(lib.appendingPathComponent("Caches")) {
        let n = u.lastPathComponent
        if n.hasPrefix("com.apple.") || n.hasPrefix(".") || n == "CloudKit" { continue }
        if live.uses(n) { trace("Omet \(u.path): l'app és oberta"); continue }
        add("Memòries cau", u, safe: true)
    }
    if run(["-U", "\(getuid())", "-f", "_npx/"], tool: "/usr/bin/pgrep").0 == 0 {
        w.append("npx està en ús (per exemple, per Claude Code): els seus paquets s'ometen.")
    } else { add("Memòries cau", home.appendingPathComponent(".npm/_npx"), safe: true, note: "es tornen a baixar", name: "Paquets de npx") }
    let boxes = lib.appendingPathComponent("Containers")
    if hasDiskAccess() {
        for box in children(boxes) {
            let id = box.lastPathComponent
            if id.hasPrefix("com.apple.") && id != "com.apple.Safari" || live.open(id) || live.uses(id) { continue }
            for u in children(box.appendingPathComponent("Data/Library/Caches")) where allowed(u, base: home) {
                let safari = id == "com.apple.Safari"
                add("Memòries cau", u, safe: safari, note: safari ? "" : "pot incloure contingut baixat", name: "\(safari ? "Safari" : id) · \(u.lastPathComponent)")
            }
        }
    }
    if !live.open("com.apple.dt.Xcode"), let c = userDir(_CS_DARWIN_USER_CACHE_DIR),
       run(["-x", "clang|swiftc|swift-frontend|swift-build|xcodebuild"], tool: "/usr/bin/pgrep").0 != 0 {
        add("Xcode", c.appendingPathComponent("clang"), base: c, safe: true, note: "es recompila", name: "Compilador clang")
    }
    add("Memòries cau", home.appendingPathComponent(".npm/_cacache"), safe: true, name: "npm")
    if !live.open("com.apple.dt.Xcode") {
        for u in children(lib.appendingPathComponent("Developer/Xcode/DerivedData")) { add("Xcode", u, safe: true, note: "es recompila") }
    }
    for u in children(lib.appendingPathComponent("Logs")) where !live.uses(u.lastPathComponent) {
        add("Registres de més de 14 dies", u, safe: true, minAge: 14)
    }
    if let t = userDir(_CS_DARWIN_USER_TEMP_DIR) {
        for u in children(t) where !u.lastPathComponent.hasPrefix("com.apple.") && !u.lastPathComponent.hasPrefix(".") && !live.uses(u.lastPathComponent) {
            add("Temporals de més de 3 dies", u, base: t, safe: true, minAge: 3)
        }
        if live.open("com.google.Chrome") {
            w.append("Chrome és obert: tanca'l i torna a analitzar per incloure'n els fitxers.")
        } else {
            let x = t.deletingLastPathComponent().appendingPathComponent("X")
            add("Chrome", x.appendingPathComponent("com.google.Chrome.code_sign_clone"), base: x, safe: true, note: "clons: poc espai real", name: "Còpies temporals de Chrome", showClone: true)
            let ch = lib.appendingPathComponent("Application Support/Google/Chrome")
            add("Chrome", ch.appendingPathComponent("component_crx_cache"), safe: true, note: "es tornen a baixar", name: "Components descarregats")
            add("Chrome", ch.appendingPathComponent("extensions_crx_cache"), safe: true, note: "es tornen a baixar", name: "Instal·ladors d'extensions")
            add("Chrome", ch.appendingPathComponent("SODALanguagePacks"), safe: false, note: "es torna a baixar si cal", name: "Veu per a subtítols")
            add("Chrome", lib.appendingPathComponent("Application Support/Google/Chrome/OptGuideOnDeviceModel"), safe: false, note: "Chrome el pot tornar a baixar", name: "Model d'IA local")
        }
    }
    if worker != nil { return (r.sorted { $0.size > $1.size }, w) }
    doing("Consulta els simuladors")
    let (dc, dd) = simctl(["list", "devices", "-j"])
    if dc == 0, let j = try? JSONSerialization.jsonObject(with: dd) as? [String: Any], let groups = j["devices"] as? [String: [[String: Any]]] {
        for (rt, list) in groups {
            let ver = rt.components(separatedBy: "SimRuntime.").last ?? rt
            for d in list where (d["state"] as? String) == "Shutdown" {
                guard let id = d["udid"] as? String, let path = d["dataPath"] as? String else { continue }
                let dead = (d["isAvailable"] as? Bool) == false
                let size = measure(URL(fileURLWithPath: path).deletingLastPathComponent()).0
                r.append(Item(id: id, group: "Dades dels simuladors", name: "\(d["name"] as? String ?? id) · \(ver)", kind: .device(id), size: size, safe: false,
                              note: dead ? "inservible; n'esborra les dades" : "n'esborra les apps i dades"))
            }
        }
    }
    let (code, data) = simctl(["runtime", "list", "-j"])
    if code == 0, let j = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
        for (k, v) in j where (v["deletable"] as? Bool) == true {
            let ver = v["version"] as? String ?? "?", b = v["build"] as? String ?? ""
            let plat = (v["platformIdentifier"] as? String ?? "").contains("iphone") ? "iOS" : "Simulador"
            r.append(Item(id: k, group: "Simuladors", name: "\(plat) \(ver) (\(b))", kind: .runtime(k),
                          size: (v["sizeBytes"] as? NSNumber)?.int64Value ?? 0, safe: false, note: "es pot tornar a baixar des d'Xcode"))
        }
    }
    return (r.sorted { $0.size > $1.size }, w)
}

func freeSpace() -> Int64 {
    var s = statfs()
    return statfs("/System/Volumes/Data", &s) == 0 ? Int64(s.f_bavail) * Int64(s.f_bsize) : 0
}
func fmt(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

/// Torna a analitzar abans d'esborrar: si una app s'ha obert entremig, se salta.
func encode<T: Encodable>(_ x: T) -> String { (try? JSONEncoder().encode(x).base64EncodedString()) ?? "" }
func decode<T: Decodable>(_ t: T.Type, _ s: String) -> T? {
    Data(base64Encoded: s.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { try? JSONDecoder().decode(t, from: $0) }
}

/// chosen nil = només analitza. Per a un altre usuari, macOS demana la contrasenya d'administrador.
func perform(_ user: Account, _ chosen: Set<String>?, _ pr: Progress?) -> Report? {
    if user.uid == getuid() {
        let (n, e) = chosen.map { clean($0, pr) } ?? (0, [])
        if chosen != nil { trace("Torna a analitzar després de la neteja") }
        let s = scan()
        return Report(items: s.items, warnings: s.warnings, done: n, errors: e)
    }
    guard let exe = Bundle.main.executablePath else { return nil }
    trace("Demana la contrasenya d'un administrador per \(chosen == nil ? "analitzar" : "netejar") \(user.id)")
    doing("Treballa amb els permisos de \(user.id)")
    defer { doing(nil) }
    let script = ["on run argv", "set c to \"\"", "repeat with a in argv", "set c to c & quoted form of (a as text) & space", "end repeat",
                  "return do shell script c with administrator privileges", "end run"].flatMap { ["-e", $0] }
    let extra = chosen.map { [encode($0)] + (pr.map { [$0.dir.path] } ?? []) } ?? []
    let (code, out) = run(script + [exe, "--worker", user.id] + extra, tool: "/usr/bin/osascript")
    trace(code == 0 ? "Procés de \(user.id) acabat" : "Procés de \(user.id) no completat (codi \(code))")
    return code == 0 ? decode(Report.self, String(decoding: out, as: UTF8.self)) : nil
}

/// Carpeta compartida amb el procés auxiliar: ell hi escriu el recompte; l'app hi crea «stop».
struct Progress: Sendable {
    let dir: URL
    var file: URL { dir.appendingPathComponent("count") }
    var logFile: URL { dir.appendingPathComponent("log") }
    var stopFile: URL { dir.appendingPathComponent("stop") }
    static func make() -> Progress? {
        let d = URL(fileURLWithPath: "/private/tmp/headroom-\(UUID().uuidString)")
        guard mkdir(d.path, 0o755) == 0, chmod(d.path, 0o755) == 0 else { return nil }
        let p = Progress(dir: d)
        guard fm.createFile(atPath: p.file.path, contents: nil), chmod(p.file.path, 0o666) == 0,
              // Els altres usuaris hi poden escriure, però no llegir-lo: conté noms de fitxers.
              fm.createFile(atPath: p.logFile.path, contents: nil, attributes: [.posixPermissions: 0o600]), chmod(p.logFile.path, 0o622) == 0 else { return nil }
        return p
    }
    var stopped: Bool { access(stopFile.path, F_OK) == 0 }
    func stop() { _ = fm.createFile(atPath: stopFile.path, contents: nil) }
    func read() -> Int { (try? String(contentsOf: file, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0 }
    func write(_ n: Int) {
        let fd = open(file.path, O_WRONLY | O_NOFOLLOW)
        guard fd >= 0 else { return }
        let t = Array(String(format: "%020d", n).utf8)
        _ = pwrite(fd, t, t.count, 0)
        close(fd)
    }
    func append(_ line: String) {
        let fd = open(logFile.path, O_WRONLY | O_APPEND | O_NOFOLLOW)
        guard fd >= 0 else { return }
        let t = Array((line + "\n").utf8)
        _ = Darwin.write(fd, t, t.count)
        close(fd)
    }
    /// Línies senceres escrites des de la posició indicada, que avança.
    func lines(from pos: inout UInt64) -> [String] {
        guard let h = try? FileHandle(forReadingFrom: logFile) else { return [] }
        defer { try? h.close() }
        guard (try? h.seek(toOffset: pos)) != nil, let d = try? h.read(upToCount: 4_000_000), let end = d.lastIndex(of: 10) else { return [] }
        pos += UInt64(end - d.startIndex + 1)
        return String(decoding: d[..<end], as: UTF8.self).components(separatedBy: "\n")
    }
    func remove() { try? fm.removeItem(at: dir) }
}

enum Removal { case ok, stopped, failed(String) }

/// Esborra sense seguir enllaços ni sortir del disc, comptant i comprovant si s'ha demanat aturar.
func removeTree(_ u: URL, _ pr: Progress?, _ n: inout Int) -> Removal {
    var args: [UnsafeMutablePointer<CChar>?] = [strdup(u.path), nil]
    defer { free(args[0]) }
    guard let t = fts_open(&args, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return .failed(String(cString: strerror(errno))) }
    defer { fts_close(t) }
    var fail: String?
    while let e = fts_read(t) {
        let info = Int32(e.pointee.fts_info)
        if info == FTS_D { continue }
        if info == FTS_DNR || info == FTS_ERR || info == FTS_NS {
            if e.pointee.fts_errno != ENOENT, fail == nil { fail = String(cString: strerror(e.pointee.fts_errno)) }
            continue
        }
        let bad = info == FTS_DP ? rmdir(e.pointee.fts_accpath) : unlink(e.pointee.fts_accpath)
        if bad != 0 && errno != ENOENT {
            if fail == nil { fail = String(cString: strerror(errno)) }
        } else { n += 1 }
        if n % 200 == 0 { doing("Esborra \(String(cString: e.pointee.fts_path))") }
        if n % 200 == 0, let pr {
            pr.write(n)
            if pr.stopped { return .stopped }
        }
    }
    return fail.map { .failed($0) } ?? .ok
}

func clean(_ chosen: Set<String>, _ pr: Progress?) -> (Int, [String]) { erase(chosen, from: scan().items, pr) }

func erase(_ chosen: Set<String>, from now: [Item], _ pr: Progress?) -> (Int, [String]) {
    var n = 0
    var done = 0
    var errs: [String] = []
    let missing = chosen.subtracting(now.map(\.id)).count
    defer { doing(nil) }
    if missing > 0 { trace("Omet \(missing) elements: estan en ús o han canviat"); errs.append("\(missing) elements omesos perquè ara estan en ús o han canviat.") }
    for i in now where chosen.contains(i.id) {
        if pr?.stopped == true { errs.append("Aturat a petició teva."); break }
        let before = done, failed = errs.count
        defer {
            if done > before { trace("  Esborrat: \(i.name)") }
            else if errs.count > failed { trace("  Error: \(errs.last ?? i.name)") }
            else { trace("  Aturat a mig esborrar: \(i.name)") }
        }
        switch i.kind {
        case .path(let u):
            trace("Esborra \(u.path) (fins a \(fmt(i.size)))"); doing("Esborra \(u.path)")
            switch removeTree(u, pr, &n) {
            case .ok: done += 1
            case .stopped: break
            case .failed(let m): errs.append("\(i.name): \(m)")
            }
        case .device(let k):
            trace("Executa simctl delete \(k) (\(i.name))"); doing("Esborra \(i.name)")
            if simctl(["delete", k]).0 == 0 { done += 1 } else { errs.append("\(i.name): no s'ha pogut esborrar") }
        case .runtime(let k):
            trace("Executa simctl runtime delete \(k) (\(i.name))"); doing("Esborra \(i.name)")
            if simctl(["runtime", "delete", k]).0 == 0 { done += 1 } else { errs.append("\(i.name): no s'ha pogut esborrar") }
        }
    }
    if pr?.stopped == true && !errs.contains("Aturat a petició teva.") { errs.append("Aturat a petició teva.") }
    return (done, errs)
}

func hasDiskAccess() -> Bool {
    let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
    if fd >= 0 { close(fd); return true }
    return false
}
@MainActor func openDiskAccess() {
    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!)
}

/// Opció de l'usuari: demana un administrador abans d'esborrar res que no vingui marcat per defecte.
/// Evita errors, però no és una barrera de seguretat: el Finder pot esborrar els mateixos fitxers.
let lockKey = "adminForRisky"
func isRisky(_ chosen: Set<String>, in items: [Item]) -> Bool {
    !chosen.isSubset(of: Set(items.filter(\.safe).map(\.id)))
}

/// Només comprova la contrasenya d'un administrador; no executa res com a root ni en conserva el permís.
func askAdmin(_ why: String) -> Bool {
    var ref: AuthorizationRef?
    guard AuthorizationCreate(nil, nil, [], &ref) == errAuthorizationSuccess, let ref else { return false }
    defer { AuthorizationFree(ref, [.destroyRights]) }
    return "system.privilege.admin".withCString { right in
        kAuthorizationEnvironmentPrompt.withCString { key in
            why.withCString { text in
                var item = AuthorizationItem(name: right, valueLength: 0, value: nil, flags: 0)
                var prompt = AuthorizationItem(name: key, valueLength: strlen(text), value: UnsafeMutableRawPointer(mutating: text), flags: 0)
                return withUnsafeMutablePointer(to: &item) { i in
                    withUnsafeMutablePointer(to: &prompt) { p in
                        var rights = AuthorizationRights(count: 1, items: i), env = AuthorizationEnvironment(count: 1, items: p)
                        return AuthorizationCopyRights(ref, &rights, &env, [.interactionAllowed, .extendRights], nil) == errAuthorizationSuccess
                    }
                }
            }
        }
    }
}
func approved(risky: Bool) async -> Bool {
    guard risky, UserDefaults.standard.bool(forKey: lockKey) else { return true }
    trace("Demana la contrasenya d'un administrador"); doing("Espera la contrasenya")
    let ok = await Task.detached { askAdmin("Headroom vol esborrar definitivament elements delicats.") }.value
    trace(ok ? "Contrasenya acceptada" : "Contrasenya no acceptada: no s'esborra res"); doing(nil)
    return ok
}
let refused = "Cal la contrasenya d'un administrador. No s'ha esborrat res."

@MainActor final class Model: ObservableObject {
    static let shared = Model()
    @Published private(set) var lock = UserDefaults.standard.bool(forKey: lockKey)
    /// Activar-la és lliure; desactivar-la també demana un administrador.
    func setLock(_ on: Bool) async {
        if !on {
            guard await Task.detached(operation: { askAdmin("Headroom vol deixar de demanar la contrasenya per als elements delicats.") }).value else { return }
        }
        UserDefaults.standard.set(on, forKey: lockKey)
        lock = on
    }
    /// Treu de la taula el que s'ha esborrat de la Paperera des de l'explorador.
    func forgetErasedTrash() {
        free = freeSpace()
        guard isMe else { return }   // els fitxers d'un altre usuari no es veuen, però hi són
        let gone = Set(items.filter { $0.group == "Paperera" && device(URL(fileURLWithPath: $0.id)) == nil }.map(\.id))
        items.removeAll { gone.contains($0.id) }
        sel.subtract(gone)
    }
    @Published var items: [Item] = []
    @Published var sel: Set<String> = []
    @Published var busy = false
    @Published var free = freeSpace()
    @Published var messages: [String] = []
    var groups: [(String, [Item])] {
        Dictionary(grouping: items, by: \.group).sorted { a, b in a.value.reduce(0) { $0 + $1.size } > b.value.reduce(0) { $0 + $1.size } }.map { ($0.key, $0.value) }
    }
    var total: Int64 { items.filter { sel.contains($0.id) }.reduce(0) { $0 + $1.size } }
    var users = accounts()
    @Published var user: String = NSUserName()
    @Published var scanned = false
    @Published var simulate = UserDefaults.standard.bool(forKey: "simulate") {
        didSet { UserDefaults.standard.set(simulate, forKey: "simulate") }
    }
    func simulateNow() {
        let n = items.filter { sel.contains($0.id) }.count
        for i in items where sel.contains(i.id) { trace("Simulació: s'esborraria \(i.id) (fins a \(fmt(i.size)))") }
        messages = ["Simulació: s'esborrarien \(n) elements, fins a \(fmt(total)). No s'ha esborrat res."]
    }
    @Published var access = hasDiskAccess()
    @Published var count = 0
    @Published var expected = 0
    @Published var stopping = false
    @Published var progress: Progress?
    func stop() { progress?.stop(); stopping = true }
    var account: Account? { users.first { $0.id == user } }
    var isMe: Bool { account?.uid == getuid() }
    func switched() async {
        items = []; sel = []; messages = []; scanned = false
        if isMe { await work(nil) }   // per als altres, espera que premis el botó
    }
    func emptyTrash() async {
        guard isMe, !busy, !simulate else { return }
        busy = true
        guard await approved(risky: true) else { busy = false; messages = [refused]; return }
        let before = freeSpace()
        trace("Demana al Finder que buidi la Paperera"); doing("El Finder buida la Paperera")
        let ok = await Task.detached {
            run(["-e", "with timeout of 3600 seconds", "-e", "tell application \"Finder\" to empty trash", "-e", "end timeout"], tool: "/usr/bin/osascript").0 == 0
        }.value
        trace(ok ? "El Finder ha buidat la Paperera" : "El Finder no ha buidat la Paperera"); doing(nil)
        busy = false
        let gain = max(0, freeSpace() - before)
        await work(nil)
        messages.insert(ok ? "El Finder ha buidat la Paperera. Espai real guanyat: \(fmt(gain))."
            : "No s'ha pogut buidar la Paperera. Si ja és buida, no cal fer res; si no, permet que Headroom controli el Finder a Privadesa i seguretat → Automatització.", at: 0)
    }
    func work(_ chosen: Set<String>?) async {
        guard let acc = account, !busy, chosen == nil || !simulate else { return }
        busy = true
        // Per a un altre usuari, macOS ja demana sempre la contrasenya.
        if let chosen, isMe, !(await approved(risky: isRisky(chosen, in: items))) { busy = false; messages = [refused]; return }
        var pr: Progress?
        if chosen != nil {
            pr = Progress.make()
            guard pr != nil else { busy = false; messages = ["No s'ha pogut preparar la neteja. No s'ha esborrat res."]; return }
        }
        let before = freeSpace()
        count = 0; stopping = false; progress = pr
        expected = chosen.map { c in items.filter { c.contains($0.id) }.reduce(0) { $0 + $1.count } } ?? 0
        var pos: UInt64 = 0
        let poll = pr.map { p in Task { while !Task.isCancelled { count = p.read(); p.lines(from: &pos).forEach(trace); try? await Task.sleep(for: .milliseconds(500)) } } }
        let rep = await Task.detached { perform(acc, chosen, pr) }.value
        poll?.cancel(); pr?.lines(from: &pos).forEach(trace); pr?.remove(); progress = nil; access = hasDiskAccess()
        free = freeSpace(); busy = false
        guard let rep else {
            items = []; sel = []; scanned = false
            messages = ["No s'ha completat: contrasenya cancel·lada o accés denegat. Torna a analitzar per veure l'estat actual."]
            return
        }
        items = rep.items; sel = Set(rep.items.filter(\.safe).map(\.id)); scanned = true
        let head = chosen == nil ? [] : ["\(rep.done) elements esborrats. Espai real guanyat: \(fmt(max(0, free - before)))."]
        messages = head + rep.errors + rep.warnings
    }
}

if worker != nil {
    _ = home   // abans de res, renuncia als privilegis
    var rep = Report(items: [], warnings: [], done: 0, errors: [])
    if CommandLine.arguments.count >= 4 {
        guard let c = decode(Set<String>.self, CommandLine.arguments[3]) else { exit(4) }
        let a = CommandLine.arguments
        let pr = a.count >= 5 ? Progress(dir: URL(fileURLWithPath: a[4])) : nil
        Trace.shared.out = pr
        (rep.done, rep.errors) = clean(c, pr)
    }
    (rep.items, rep.warnings) = scan()
    print(encode(rep))
} else if CommandLine.arguments.contains("--volumes") {
    externalVolumes().forEach { print($0.name, fmt($0.space.free), "lliures de", fmt($0.space.total)) }
} else if CommandLine.arguments.contains("--users") {
    accounts().forEach { print($0.id, $0.uid) }
} else if CommandLine.arguments.contains("--scan") {
    let s = scan()
    print("Lliure: \(fmt(freeSpace()))")
    for i in s.items { print(i.safe ? "[x]" : "[ ]", i.group, "|", i.name, "|", fmt(i.size), "|", i.note) }
    s.warnings.forEach { print("AVÍS:", $0) }
    print("Marcat per defecte:", fmt(s.items.filter(\.safe).reduce(0) { $0 + $1.size }))
} else if CommandLine.arguments.contains("--test") {
    let b = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("headroom-test-\(UUID())")
    let real = b.appendingPathComponent("real"), link = b.appendingPathComponent("link")
    try! fm.createDirectory(at: real, withIntermediateDirectories: true)
    fm.createFile(atPath: real.appendingPathComponent("f").path, contents: Data(count: 10000))
    try! fm.createSymbolicLink(at: link, withDestinationURL: real)
    precondition(allowed(real.appendingPathComponent("f"), base: b))
    precondition(!allowed(link, base: b))
    precondition(!allowed(link.appendingPathComponent("f"), base: b))
    precondition(!allowed(b, base: b))
    precondition(!allowed(URL(fileURLWithPath: "/etc/hosts"), base: b))
    precondition(children(link).isEmpty && measure(real).0 >= 10000)
    try! fm.removeItem(at: link)
    precondition(fm.fileExists(atPath: real.appendingPathComponent("f").path))
    let pr = Progress.make()!
    let many = b.appendingPathComponent("many")
    try! fm.createDirectory(at: many, withIntermediateDirectories: true)
    for k in 0..<1000 { fm.createFile(atPath: many.appendingPathComponent("\(k)").path, contents: nil) }
    try! fm.createSymbolicLink(at: many.appendingPathComponent("enllac"), withDestinationURL: real)
    var n = 0
    pr.stop()
    if case .stopped = removeTree(many, pr, &n) {} else { fatalError("no s'ha aturat") }
    precondition(n == 200 && pr.read() == 200)
    if case .ok = removeTree(many, nil, &n) {} else { fatalError("no s'ha esborrat") }
    precondition(n == 1002 && !fm.fileExists(atPath: many.path))
    precondition(fm.fileExists(atPath: real.appendingPathComponent("f").path))
    // Només s'esborra el que s'ha triat, i només si encara surt a l'anàlisi.
    func make(_ n: String) -> Item {
        let u = b.appendingPathComponent(n)
        fm.createFile(atPath: u.path, contents: nil)
        return Item(id: u.path, group: "g", name: n, kind: .path(u), size: 1, safe: true, note: "")
    }
    let x = make("x"), y = make("y"), z = make("z")
    let (gone, msgs) = erase([x.id, z.id], from: [x, y], nil)
    precondition(gone == 1 && msgs.count == 1 && !fm.fileExists(atPath: x.id))
    precondition(fm.fileExists(atPath: y.id) && fm.fileExists(atPath: z.id))
    // Amb «atura» demanat, no s'esborra res.
    precondition(erase([y.id], from: [y], pr).0 == 0 && fm.fileExists(atPath: y.id))
    // Una carpeta veïna amb el mateix prefix no hi entra, ni les rutes amb «..».
    precondition(!allowed(URL(fileURLWithPath: b.path + "-veina/f"), base: b))
    precondition(!allowed(URL(fileURLWithPath: b.path + "/real/../../f"), base: b))
    // Una carpeta bloquejada dona error i es conserva.
    let locked = b.appendingPathComponent("locked")
    try! fm.createDirectory(at: locked, withIntermediateDirectories: true)
    fm.createFile(atPath: locked.appendingPathComponent("f").path, contents: nil)
    chmod(locked.path, 0o555)
    if case .failed = removeTree(locked, nil, &n) {} else { fatalError("havia de fallar") }
    precondition(fm.fileExists(atPath: locked.appendingPathComponent("f").path))
    chmod(locked.path, 0o755)
    // Paperera d'un disc: només els elements confirmats, i mai a través d'un enllaç.
    let bin = b.appendingPathComponent("disc/.Trashes/\(getuid())"), vol = Volume(url: b.appendingPathComponent("disc"), name: "disc")
    try! fm.createDirectory(at: bin, withIntermediateDirectories: true)
    for k in ["a", "b"] { fm.createFile(atPath: bin.appendingPathComponent(k).path, contents: Data(count: 5000)) }
    try! fm.createSymbolicLink(at: bin.appendingPathComponent("enllac"), withDestinationURL: real)
    precondition(trashItems(in: vol).count == 3)
    let ok = emptyTrash(of: vol, confirmed: [bin.appendingPathComponent("a").path, bin.appendingPathComponent("enllac").path], nil)
    precondition(ok.0 == 2 && trashItems(in: vol).map(\.name) == ["b"])
    precondition(fm.fileExists(atPath: real.appendingPathComponent("f").path))
    let fake = b.appendingPathComponent("fals")
    try! fm.createDirectory(at: fake, withIntermediateDirectories: true)
    try! fm.createSymbolicLink(at: fake.appendingPathComponent(".Trashes"), withDestinationURL: vol.url.appendingPathComponent(".Trashes"))
    precondition(trashItems(in: Volume(url: fake, name: "fals")).isEmpty)
    // Una Paperera que no existeix és buida; una que no es pot llegir, no.
    precondition(readTrash(in: Volume(url: real, name: "real"))?.isEmpty == true)
    chmod(bin.path, 0)
    precondition(readTrash(in: vol) == nil && trashItems(in: vol).isEmpty)
    chmod(bin.path, 0o755)
    precondition(readTrash(in: vol)?.count == 1)
    // Només els elements que no venen marcats per defecte, o desconeguts, són delicats.
    let risky = Item(id: "r", group: "g", name: "r", kind: .device("r"), size: 1, safe: false, note: "")
    precondition(!isRisky([x.id], in: [x, risky]) && isRisky([x.id, "r"], in: [x, risky]) && isRisky(["?"], in: [x]))
    let ts = treeSize(real)!
    precondition(ts.size >= 10000 && !ts.partial)
    // Registre: una línia per acció, rutes curtes, i els altres usuaris no el poden llegir.
    precondition(Trace.tidy("Esborra \(home.path)/a\nb") == "Esborra ~/a b")
    var pos: UInt64 = 0
    pr.append("u"); pr.append("dos")
    precondition(pr.lines(from: &pos) == ["u", "dos"] && pr.lines(from: &pos).isEmpty)
    pr.append("tres")
    precondition(pr.lines(from: &pos) == ["tres"])
    var ls = stat()
    precondition(lstat(pr.logFile.path, &ls) == 0 && ls.st_mode & 0o777 == 0o622)
    precondition(Trace.shared.read(since: -1)!.lines.contains { $0.text.hasPrefix("Esborra ") })
    pr.remove()
    try! fm.removeItem(at: b)
    print("Accés complet:", hasDiskAccess())
    print("Proves OK")
} else {
    #if SNAPSHOT
    MainActor.assumeIsolated { snapshots(CommandLine.arguments[1]) }
    #else
    Headroom.main()
    #endif
}
