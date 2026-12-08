import AppKit
import SwiftUI

struct Volume: Identifiable, Hashable, Sendable {
    let url: URL, name: String
    var id: String { url.path }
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
        if n % 500 == 0 && Task.isCancelled { return nil }
        switch Int32(e.pointee.fts_info) {
        case FTS_DP: continue
        case FTS_DNR, FTS_ERR, FTS_NS: partial = true
        default: size += Int64(e.pointee.fts_statp.pointee.st_blocks) * 512
        }
    }
    return Task.isCancelled ? nil : (size, partial)
}

struct Entry: Identifiable, Sendable {
    let url: URL, isDir: Bool
    var size: Int64?
    var partial = false
    var id: String { url.path }
}

/// Elements de la Paperera d'aquest usuari en un disc. La carpeta no pot ser cap enllaç.
func trashItems(in volume: URL) -> [Item] {
    let dir = volume.appendingPathComponent(".Trashes/\(getuid())")
    guard allowed(dir, base: volume) else { return [] }
    return children(dir).filter { $0.lastPathComponent != ".DS_Store" }.map { u in
        let m: (Int64, Date, Int) = isLink(u) ? (0, Date(), 1) : measure(u)
        return Item(id: u.path, group: "Paperera", name: u.lastPathComponent, kind: .path(u), size: m.0, safe: false, note: "", count: m.2)
    }
}

/// Torna a llegir la Paperera i n'esborra només els elements confirmats.
func emptyTrash(of volume: URL, confirmed: Set<String>, _ pr: Progress?) -> (Int, [String]) {
    erase(confirmed, from: trashItems(in: volume), pr)
}

@MainActor final class Explorer: ObservableObject {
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
        if let v = volume, !volumes.contains(v) { choose(nil) }
    }
    func choose(_ v: Volume?) {
        guard progress == nil else { return }
        job?.cancel(); cache = [:]; entries = []; trash = []; message = nil; problem = nil; scanning = false
        volume = v; dir = v?.url
        if let v { go(v.url); loadTrash() }
    }
    func loadTrash() {
        guard let v = volume else { return }
        Task {
            let t = await Task.detached { trashItems(in: v.url) }.value
            if volume == v { trash = t }
        }
    }
    func cancel() { job?.cancel(); scanning = false }
    func refresh() { cache = [:]; if let dir { go(dir) }; loadTrash() }

    func go(_ u: URL) {
        job?.cancel()
        dir = u; problem = nil
        if let c = cache[u.path] { entries = c; scanning = false; return }
        entries = []; scanning = true
        job = Task {
            let start: [Entry]? = await Task.detached {
                guard let names = try? fm.contentsOfDirectory(atPath: u.path) else { return nil }
                return names.compactMap { n in
                    let c = u.appendingPathComponent(n)
                    var s = stat()
                    guard lstat(c.path, &s) == 0 else { return nil }
                    let type = s.st_mode & S_IFMT
                    if type == S_IFDIR { return Entry(url: c, isDir: true) }
                    return type == S_IFREG ? Entry(url: c, isDir: false, size: Int64(s.st_blocks) * 512) : nil
                }
            }.value
            if Task.isCancelled { return }
            guard let start else { scanning = false; problem = "No es pot llegir aquesta carpeta."; return }
            entries = sorted(start)
            for e in start where e.isDir {
                let t = Task.detached { treeSize(e.url) }
                let r = await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
                if Task.isCancelled { return }
                if let r, let k = entries.firstIndex(where: { $0.id == e.id }) {
                    entries[k].size = r.size; entries[k].partial = r.partial
                    entries = sorted(entries)
                }
            }
            scanning = false
            cache[u.path] = entries
        }
    }
    private func sorted(_ l: [Entry]) -> [Entry] { l.sorted { ($0.size ?? -1) > ($1.size ?? -1) } }

    func empty(_ confirmed: Set<String>) async {
        guard let v = volume, progress == nil, let pr = Progress.make() else { return }
        count = 0; stopping = false; progress = pr
        let before = v.space.free
        let poll = Task { while !Task.isCancelled { count = pr.read(); try? await Task.sleep(for: .milliseconds(500)) } }
        let (n, errs) = await Task.detached { emptyTrash(of: v.url, confirmed: confirmed, pr) }.value
        poll.cancel(); pr.remove(); progress = nil
        message = (["\(n) elements esborrats de la Paperera. Espai real guanyat: \(fmt(max(0, v.space.free - before)))."] + errs).joined(separator: " ")
        loadTrash()
    }
    func stop() { progress?.stop(); stopping = true }
}

struct ExplorerView: View {
    @ObservedObject var x: Explorer
    @ObservedObject var m: Model
    @State var ask = false
    @State var pending: [Item] = []

    var path: [URL] {
        guard let v = x.volume, var d = x.dir else { return [] }
        var l = [d]
        while d.path != v.url.path && d.path.hasPrefix(v.url.path + "/") { d = d.deletingLastPathComponent(); l.insert(d, at: 0) }
        return l
    }
    func show(_ u: URL) { NSWorkspace.shared.activateFileViewerSelecting([u]) }

    func row(_ e: Entry, top: Int64) -> some View {
        HStack(spacing: 10) {
            Button { if e.isDir { x.go(e.url) } else { show(e.url) } } label: {
                HStack(spacing: 10) {
                    Image(systemName: e.isDir ? "folder.fill" : "doc").foregroundStyle(Ink.action).frame(width: 22)
                    Text(e.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let s = e.size {
                        Capsule().fill(Ink.action.opacity(0.75)).frame(width: max(2, 110 * CGFloat(s) / CGFloat(max(top, 1))), height: 6)
                            .frame(width: 110, alignment: .trailing).accessibilityHidden(true)
                        Text(e.partial ? "≥ \(fmt(s))" : fmt(s)).monospacedDigit().frame(width: 92, alignment: .trailing)
                            .help(e.partial ? "Hi ha carpetes que no es poden llegir" : "")
                    } else { Text("Pendent").foregroundStyle(.secondary).frame(width: 92, alignment: .trailing) }
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary).opacity(e.isDir ? 1 : 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { show(e.url) } label: { Label("Mostra al Finder", systemImage: "magnifyingglass") }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Mostra al Finder")
        }.padding(.vertical, 9)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Què ocupa més espai?").font(.title2.bold())
                Spacer()
                if x.scanning {
                    ProgressView().controlSize(.small)
                    Text("Mesurant…").foregroundStyle(.secondary)
                    Button("Atura") { x.cancel() }
                }
                Toggle("Simulació", isOn: $m.simulate).toggleStyle(.checkbox).disabled(x.progress != nil).help("Mostra què s'esborraria, sense esborrar res")
                Button { x.refresh() } label: { Label("Torna a analitzar", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly).disabled(x.progress != nil).help("Torna a analitzar (⌘R)").keyboardShortcut("r")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(path, id: \.path) { u in
                        if u != path.first { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
                        Button(u == path.first ? (x.volume?.name ?? "") : u.lastPathComponent) { x.go(u) }
                            .buttonStyle(.plain).fontWeight(u == path.last ? .semibold : .regular).foregroundStyle(u == path.last ? .primary : .secondary)
                    }
                }
            }.frame(height: 18)
            if let t = x.message { Label(t, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if x.entries.isEmpty && !x.scanning {
                Text(x.problem ?? "Aquesta carpeta és buida.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        let top = x.entries.first?.size ?? 1
                        ForEach(x.entries) { e in row(e, top: top); Divider() }
                    }.padding(.trailing, 4)
                }
            }
            HStack(spacing: 12) {
                if x.progress != nil {
                    ProgressView().controlSize(.small)
                    Text("\(x.count.formatted()) fitxers esborrats").monospacedDigit()
                    Spacer()
                    Button(x.stopping ? "Aturant…" : "Atura") { x.stop() }.disabled(x.stopping)
                } else {
                    Text("Per esborrar altres fitxers, obre'ls al Finder.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(x.trash.isEmpty ? "Paperera buida" : "Buida la Paperera (\(fmt(x.trashSize)))…") {
                        if m.simulate { x.message = "Simulació: s'esborrarien \(x.trash.count) elements de la Paperera, fins a \(fmt(x.trashSize)). No s'ha esborrat res." }
                        else { pending = x.trash; ask = true }
                    }.disabled(x.trash.isEmpty)
                }
            }.controlSize(.large).frame(minHeight: 34)
        }
        .alert("Vols buidar la Paperera de \(x.volume?.name ?? "")?", isPresented: $ask) {
            Button("Cancel·la", role: .cancel) {}
            Button("Buida la Paperera", role: .destructive) { let ids = Set(pending.map(\.id)); Task { await x.empty(ids) } }
        } message: { Text("S'esborraran definitivament \(pending.count) elements, fins a \(fmt(pending.reduce(0) { $0 + $1.size })).") }
    }
}
