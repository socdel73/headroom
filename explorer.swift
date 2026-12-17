import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Volume: Identifiable, Hashable, Sendable {
    let url: URL, name: String
    var id: String { url.path }
    /// Volum de dades de macOS; la part segellada del sistema no s'hi veu ni es pot tocar.
    static let system = Volume(url: URL(fileURLWithPath: "/System/Volumes/Data"), name: "Disc de sistema")
    var isSystem: Bool { self == .system }
    var trashBase: URL { isSystem ? home : url }
    var trashDir: URL { isSystem ? home.appendingPathComponent(".Trash") : url.appendingPathComponent(".Trashes/\(getuid())") }
    var space: (total: Int64, free: Int64) {
        var s = statfs()
        guard statfs(url.path, &s) == 0 else { return (1, 0) }
        return (max(1, Int64(s.f_blocks) * Int64(s.f_bsize)), Int64(s.f_bavail) * Int64(s.f_bsize))
    }
}

/// Discos externs locals on es pot escriure. En queden fora els de xarxa i els de Time Machine.
func externalVolumes() -> [Volume] {
    var backups: Set<String> = []
    let (code, out) = run(["destinationinfo", "-X"], tool: "/usr/bin/tmutil")
    if code == 0, let p = try? PropertyListSerialization.propertyList(from: out, format: nil) as? [String: Any] {
        backups = Set((p["Destinations"] as? [[String: Any]] ?? []).compactMap { $0["MountPoint"] as? String })
    }
    let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeIsInternalKey, .volumeIsReadOnlyKey, .volumeLocalizedNameKey]
    return (fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []).compactMap { u in
        guard u.path.hasPrefix("/Volumes/"), !backups.contains(u.path),
              !fm.fileExists(atPath: u.appendingPathComponent("Backups.backupdb").path),
              let v = try? u.resourceValues(forKeys: Set(keys)),
              v.volumeIsLocal == true, v.volumeIsInternal != true, v.volumeIsReadOnly == false else { return nil }
        return Volume(url: u, name: v.volumeLocalizedName ?? u.lastPathComponent)
    }
}

/// Mida en disc, sense seguir enllaços ni sortir del disc. nil si s'ha cancel·lat.
func treeSize(_ u: URL) -> (size: Int64, partial: Bool)? {
    var args: [UnsafeMutablePointer<CChar>?] = [strdup(u.path), nil]
    defer { free(args[0]) }
    guard let t = fts_open(&args, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return (0, true) }
    defer { fts_close(t) }
    var size: Int64 = 0, partial = false, n = 0
    while let e = fts_read(t) {
        n += 1
        if n % 500 == 0 {
            if Task.isCancelled { return nil }
            doing("Mesura \(String(cString: e.pointee.fts_path))")
        }
        switch Int32(e.pointee.fts_info) {
        case FTS_DP: continue
        case FTS_DNR, FTS_ERR, FTS_NS: partial = true
        default: size += Int64(e.pointee.fts_statp.pointee.st_blocks) * 512
        }
    }
    return Task.isCancelled ? nil : (size, partial)
}

struct Entry: Identifiable, Sendable {
    let url: URL, isDir: Bool, name: String, kind: String
    var modified: Date
    var size: Int64?
    var partial = false
    var id: String { url.path }
    var sortSize: Int64 { size ?? -1 }   // el que encara no s'ha mesurat va al final
    init(url: URL, isDir: Bool, size: Int64? = nil, modified: Date = .now) {
        self.url = url; self.isDir = isDir; self.size = size; self.modified = modified
        name = url.lastPathComponent
        kind = isDir ? "Carpeta" : (url.pathExtension.isEmpty ? "Document" : UTType(filenameExtension: url.pathExtension)?.localizedDescription ?? url.pathExtension.uppercased())
    }
}

/// Elements de la Paperera d'aquest usuari en un disc; nil si no es pot llegir. La carpeta no pot ser cap enllaç.
func readTrash(in v: Volume) -> [Item]? {
    let dir = v.trashDir
    var s = stat()
    if lstat(dir.path, &s) != 0 && errno == ENOENT { return [] }
    guard allowed(dir, base: v.trashBase), let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
    return names.filter { $0 != ".DS_Store" }.map { dir.appendingPathComponent($0) }.map { u in
        let m: (Int64, Date, Int) = isLink(u) ? (0, Date(), 1) : measure(u)
        return Item(id: u.path, group: "Paperera", name: u.lastPathComponent, kind: .path(u), size: m.0, safe: false, note: "", count: m.2)
    }
}

func trashItems(in v: Volume) -> [Item] { readTrash(in: v) ?? [] }

/// Torna a llegir la Paperera i n'esborra només els elements confirmats.
func emptyTrash(of volume: Volume, confirmed: Set<String>, _ pr: Progress?) -> (Int, [String]) {
    erase(confirmed, from: trashItems(in: volume), pr)
}

@MainActor final class Explorer: ObservableObject {
    static let shared = Explorer()
    enum TrashState { case reading, ready, denied }
    @Published var trashState = TrashState.reading
    @Published var volumes: [Volume] = []
    @Published var volume: Volume?
    @Published var dir: URL?
    @Published var entries: [Entry] = []
    @Published var scanning = false
    @Published var problem: String?
    @Published var trash: [Item] = []
    @Published var message: String?
    @Published var progress: Progress?
    @Published var count = 0
    @Published var stopping = false
    private var job: Task<Void, Never>?
    private var cache: [String: [Entry]] = [:]

    var trashSize: Int64 { trash.reduce(0) { $0 + $1.size } }

    func reloadVolumes() async {
        volumes = await Task.detached { externalVolumes() }.value
        if let v = volume, !v.isSystem, !volumes.contains(v) { choose(nil) }
    }
    func choose(_ v: Volume?) {
        guard progress == nil else { return }
        job?.cancel(); cache = [:]; entries = []; trash = []; message = nil; problem = nil; scanning = false
        volume = v; dir = v?.url
        if let v { go(v.url); loadTrash() }
    }
    func loadTrash() {
        guard let v = volume else { return }
        trash = []; trashState = .reading
        Task {
            let t = await Task.detached { readTrash(in: v) }.value
            if volume == v { trash = t ?? []; trashState = t == nil ? .denied : .ready }
        }
    }
    func cancel() {
        if scanning { trace("Anàlisi de la carpeta aturada"); doing(nil) }
        job?.cancel(); scanning = false
    }
    func refresh() { cache = [:]; if let dir { go(dir) }; loadTrash() }

    func go(_ u: URL) {
        job?.cancel()
        dir = u; problem = nil
        if let c = cache[u.path] { entries = c; scanning = false; return }
        entries = []; scanning = true
        trace("Analitza la carpeta \(u.path)")
        let began = Date()
        job = Task {
            let start: [Entry]? = await Task.detached {
                guard let names = try? fm.contentsOfDirectory(atPath: u.path) else { return nil }
                return names.compactMap { n in
                    if u == Volume.system.url && n == "Volumes" { return nil }   // els altres discos
                    let c = u.appendingPathComponent(n)
                    var s = stat()
                    guard lstat(c.path, &s) == 0 else { return nil }
                    let type = s.st_mode & S_IFMT
                    let date = Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec))
                    if type == S_IFDIR { return Entry(url: c, isDir: true, modified: date) }
                    return type == S_IFREG ? Entry(url: c, isDir: false, size: Int64(s.st_blocks) * 512, modified: date) : nil
                }
            }.value
            if Task.isCancelled { return }
            guard let start else { scanning = false; problem = "No es pot llegir aquesta carpeta."; trace("No es pot llegir \(u.path)"); return }
            entries = start
            for e in start where e.isDir {
                doing("Mesura \(e.url.path)")
                let t = Task.detached { treeSize(e.url) }
                let r = await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
                if Task.isCancelled { return }
                if let r, let k = entries.firstIndex(where: { $0.id == e.id }) {
                    entries[k].size = r.size; entries[k].partial = r.partial
                }
            }
            scanning = false
            cache[u.path] = entries
            trace("Carpeta analitzada en \(Int(Date().timeIntervalSince(began).rounded())) s: \(u.path)"); doing(nil)
        }
    }
    func empty(_ confirmed: Set<String>) async {
        guard let v = volume, progress == nil, let pr = Progress.make() else { return }
        count = 0; stopping = false; progress = pr
        guard await approved(risky: true) else { pr.remove(); progress = nil; message = refused; return }
        let before = v.space.free
        let poll = Task { while !Task.isCancelled { count = pr.read(); try? await Task.sleep(for: .milliseconds(500)) } }
        let (n, errs) = await Task.detached { emptyTrash(of: v, confirmed: confirmed, pr) }.value
        poll.cancel(); pr.remove(); progress = nil
        message = (["\(n) elements esborrats de la Paperera. Espai real guanyat: \(fmt(max(0, v.space.free - before)))."] + errs).joined(separator: " ")
        // Les mides han canviat. Si la carpeta oberta era a la Paperera, torna a l'arrel.
        if let d = dir, device(d) == nil { dir = v.url }
        refresh()
    }
    func stop() { progress?.stop(); stopping = true }
}

struct ExplorerView: View {
    @ObservedObject var x: Explorer
    @ObservedObject var m: Model
    @State var ask = false
    @State var pending: [Item] = []
    @State var order = [KeyPathComparator(\Entry.sortSize, order: .reverse)]
    @State var selection: Entry.ID?

    var path: [URL] {
        guard let v = x.volume, var d = x.dir else { return [] }
        var l = [d]
        while d.path != v.url.path && d.path.hasPrefix(v.url.path + "/") { d = d.deletingLastPathComponent(); l.insert(d, at: 0) }
        return l
    }
    func show(_ u: URL) {
        let root = Volume.system.url.path
        let real = u.path.hasPrefix(root + "/") ? URL(fileURLWithPath: String(u.path.dropFirst(root.count))) : u
        show(finder: fm.fileExists(atPath: real.path) ? real : u)
    }
    func show(finder u: URL) { NSWorkspace.shared.activateFileViewerSelecting([u]) }

    func open(_ id: Entry.ID?) {
        guard let e = x.entries.first(where: { $0.id == id }) else { return }
        if e.isDir { x.go(e.url) } else { show(e.url) }
    }

    var table: some View {
        let top = max(1, x.entries.map(\.sortSize).max() ?? 1)
        return Table(x.entries.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Nom", value: \.name, comparator: .localizedStandard) { e in
                HStack(spacing: 8) {
                    Image(systemName: e.isDir ? "folder.fill" : "doc").foregroundStyle(Ink.action).frame(width: 18)
                    Text(e.name).lineLimit(1).truncationMode(.middle)
                }.help(e.name)
            }.width(min: 140, ideal: 190)
            TableColumn("Mida", value: \.sortSize) { e in
                SizeCell(size: e.size, top: top, partial: e.partial)
            }.width(min: 120, ideal: 130)
            TableColumn("Data de modificació", value: \.modified) { e in
                Text(fmtDate(e.modified)).foregroundStyle(.secondary).lineLimit(1)
            }.width(min: 110, ideal: 140)
            TableColumn("Tipus", value: \.kind, comparator: .localizedStandard) { e in Text(e.kind).foregroundStyle(.secondary).lineLimit(1) }
                .width(min: 70, ideal: 100)
        }
        .contextMenu(forSelectionType: Entry.ID.self) { ids in
            if let id = ids.first, let e = x.entries.first(where: { $0.id == id }) {
                if e.isDir { Button("Obre la carpeta") { open(id) } }
                Button("Mostra al Finder") { show(e.url) }
            }
        } primaryAction: { open($0.first) }
        .onChange(of: x.dir) { selection = nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Què ocupa més espai?").font(.title2.bold())
                Spacer()
                if x.scanning {
                    ProgressView().controlSize(.small)
                    Button("Atura") { x.cancel() }
                }
                if x.volume?.isSystem == true { ModePicker(m: m, x: x) }
                Toggle("Simulació", isOn: $m.simulate).toggleStyle(.checkbox).disabled(x.progress != nil).help("Mostra què s'esborraria, sense esborrar res")
                Button { x.refresh() } label: { Label("Torna a analitzar", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly).disabled(x.progress != nil).help("Torna a analitzar (⌘R)").keyboardShortcut("r")
            }
            HStack(spacing: 10) {
            Button { if path.count > 1 { x.go(path[path.count - 2]) } } label: { Label("Carpeta superior", systemImage: "arrow.up") }
                .labelStyle(.iconOnly).disabled(path.count < 2).help("Carpeta superior (⌘↑)").keyboardShortcut(.upArrow)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(path, id: \.path) { u in
                        if u != path.first { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
                        Button(u == path.first ? (x.volume?.name ?? "") : u.lastPathComponent) { x.go(u) }
                            .buttonStyle(.plain).fontWeight(u == path.last ? .semibold : .regular).foregroundStyle(u == path.last ? .primary : .secondary)
                    }
                }
            }.frame(height: 22)
            Button("Mostra al Finder") { if let e = x.entries.first(where: { $0.id == selection }) { show(e.url) } }.disabled(selection == nil)
            }
            if let t = x.message { Label(t, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if x.entries.isEmpty && !x.scanning {
                Text(x.problem ?? "Aquesta carpeta és buida.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                table
            }
            HStack(spacing: 12) {
                if x.progress != nil {
                    ProgressView().controlSize(.small)
                    Text("\(x.count.formatted()) fitxers esborrats").monospacedDigit()
                    Spacer()
                    Button(x.stopping ? "Aturant…" : "Atura") { x.stop() }.disabled(x.stopping)
                } else {
                    Text(x.trashState == .denied ? "No es pot llegir la Paperera. Comprova l'accés complet al disc." : "Fes doble clic per obrir una carpeta.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(x.trashState == .denied ? "Paperera sense accés" : x.trashState == .reading ? "Llegint la Paperera…" : x.trash.isEmpty ? "Paperera buida" : "Buida la Paperera (\(fmt(x.trashSize)))…") {
                        if m.simulate { x.trash.forEach { trace("Simulació: s'esborraria \($0.id)") }; x.message = "Simulació: s'esborrarien \(x.trash.count) elements de la Paperera, fins a \(fmt(x.trashSize)). No s'ha esborrat res." }
                        else { pending = x.trash; ask = true }
                    }.disabled(x.trash.isEmpty)
                }
            }.controlSize(.large).frame(minHeight: 34)
        }
        .alert("Vols buidar la Paperera de \(x.volume?.name ?? "")?", isPresented: $ask) {
            Button("Cancel·la", role: .cancel) {}
            Button("Buida la Paperera", role: .destructive) { let ids = Set(pending.map(\.id)); Task { await x.empty(ids); m.forgetErasedTrash() } }
        } message: { Text("S'esborraran definitivament \(pending.count) elements, fins a \(fmt(pending.reduce(0) { $0 + $1.size }))." + (m.lock ? adminNote : "")) }
    }
}

let adminNote = " Caldrà la contrasenya d'un administrador."

func fmtDate(_ d: Date?) -> String {
    d?.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(Locale(identifier: "ca_ES"))) ?? "—"
}

struct SizeCell: View {
    let size: Int64?, top: Int64
    var partial = false
    var body: some View {
        if let s = size {
            HStack(spacing: 8) {
                Capsule().fill(Ink.action.opacity(0.75)).frame(width: max(2, 44 * CGFloat(s) / CGFloat(max(top, 1))), height: 5)
                    .frame(width: 44, alignment: .leading).accessibilityHidden(true)
                Text(s == 0 ? "—" : partial ? "≥ \(fmt(s))" : fmt(s)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    .help(partial ? "Hi ha carpetes que no es poden llegir" : "")
            }
        } else { Text("Pendent").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing) }
    }
}

/// Només al disc de sistema: netejar o explorar.
struct ModePicker: View {
    @ObservedObject var m: Model
    @ObservedObject var x: Explorer
    var body: some View {
        Picker("Vista", selection: Binding(get: { x.volume != nil }, set: { x.choose($0 ? .system : nil) })) {
            Text("Neteja").tag(false)
            Text("Explora").tag(true)
        }.pickerStyle(.segmented).labelsHidden().fixedSize().disabled(m.busy || x.progress != nil)
    }
}
