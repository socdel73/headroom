import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Colors de la icona: petroli, escuma i ambre (només per al que s'esborrarà).
enum Ink {
    static let petrol = Color(red: 0.035, green: 0.275, blue: 0.31)
    static let foam = Color(red: 0.86, green: 0.95, blue: 0.93)
    static let amber = Color(red: 0.96, green: 0.70, blue: 0.20)
    static let action = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(red: 0.08, green: 0.50, blue: 0.50, alpha: 1) : NSColor(red: 0.03, green: 0.40, blue: 0.43, alpha: 1) })
}

func totalSpace() -> Int64 {
    var s = statfs()
    return statfs("/System/Volumes/Data", &s) == 0 ? max(1, Int64(s.f_blocks) * Int64(s.f_bsize)) : 1
}

func about(_ group: String) -> (icon: String, text: String) {
    switch group {
    case "Paperera": ("trash", "S'esborra per sempre. Revisa-la abans.")
    case "Memòries cau": ("square.stack.3d.up", "Es tornen a crear. Algunes apps aniran més lentes el primer cop.")
    case "Xcode": ("hammer", "La pròxima compilació trigarà una mica més.")
    case "Chrome": ("globe", "Chrome ho torna a baixar si ho necessita.")
    case "Simuladors": ("iphone", "Versions d'iOS per provar apps. Es poden tornar a baixar.")
    case "Dades dels simuladors": ("iphone.gen3", "Apps i dades de prova. No es poden recuperar.")
    case let g where g.hasPrefix("Registres"): ("doc.text", "Historial antic de les apps.")
    case let g where g.hasPrefix("Temporals"): ("clock", "Fitxers de pas que ja no es fan servir.")
    default: ("folder", "")
    }
}

/// El disc a escala: a baix el que ocupes, en ambre el que marques, a dalt el marge lliure.
struct Tank: View {
    let total: Int64, free: Int64, selected: Int64
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        GeometryReader { g in
            let inset: CGFloat = 13, h = max(0, g.size.height - inset * 2)
            let used = max(0, total - free), sel = min(selected, used)
            let usedH = h * CGFloat(used) / CGFloat(total)
            let selH = sel > 0 ? min(usedH, max(4, h * CGFloat(sel) / CGFloat(total))) : 0
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Ink.foam, lineWidth: 6)
                VStack(spacing: 0) {
                    Ink.amber.frame(height: selH)
                    Ink.foam.frame(height: max(0, usedH - selH))
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(inset)
            }
            .animation(still ? nil : .spring(duration: 0.55, bounce: 0.15), value: selected)
            .animation(still ? nil : .spring(duration: 0.9, bounce: 0.1), value: free)
        }
        .accessibilityElement()
        .accessibilityLabel("Disc: \(fmt(free)) lliures de \(fmt(total)). Seleccionat per esborrar: \(fmt(selected)).")
    }
}

struct Side: View {
    @ObservedObject var m: Model
    @ObservedObject var x: Explorer
    var body: some View {
        let space = x.volume?.space ?? (total: totalSpace(), free: m.free)
        let total = space.total, free = space.free
        VStack(alignment: .leading, spacing: 0) {
            if !x.volumes.isEmpty {
                Picker("Disc", selection: Binding(get: { x.volume?.isSystem == true ? nil : x.volume }, set: { x.choose($0) })) {
                    Text("Disc de sistema").tag(Volume?.none)
                    ForEach(x.volumes) { v in Text(v.name).tag(Volume?.some(v)) }
                }.labelsHidden().environment(\.colorScheme, .dark).disabled(m.busy || x.progress != nil).padding(.bottom, 16)
            }
            Text(fmt(free)).font(.system(size: 32, weight: .bold).width(.expanded))
                .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
            Text("lliures de \(fmt(total))").font(.title3).opacity(0.85)
            Tank(total: total, free: free, selected: x.volume == nil ? m.total : 0).frame(width: 148).frame(maxWidth: .infinity).padding(.vertical, 22)
            Group {
                if x.volume != nil { Text("\(fmt(max(0, total - free))) ocupats") }
                else if m.total > 0 {
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 3).fill(Ink.amber).frame(width: 12, height: 12)
                        Text("Fins a \(fmt(m.total)) per esborrar")
                    }
                } else { Text("No has marcat res") }
            }.font(.callout).frame(height: 18)
        }
        .foregroundStyle(Ink.foam)
        .padding(EdgeInsets(top: 48, leading: 24, bottom: 24, trailing: 24))
        .frame(width: 240)
        .frame(maxHeight: .infinity)
        .background(Ink.petrol)
    }
}

struct CleanRow: Identifiable {
    let id: String, name: String, icon: String, info: String
    let items: [Item]
    var children: [CleanRow] = []
    var size: Int64 { items.reduce(0) { $0 + $1.size } }
    var modified: Date? { items.compactMap(\.modified).max() }
    var sortDate: Date { modified ?? .distantPast }
}

struct CleanTable: View {
    @ObservedObject var m: Model
    @State var open: Set<String> = []
    @State var selection: String?
    @State var order = [KeyPathComparator(\CleanRow.size, order: .reverse)]

    var rows: [CleanRow] {
        m.groups.map { g, items in
            let info = about(g)
            return CleanRow(id: "grup:" + g, name: g, icon: info.icon, info: info.text, items: items,
                            children: items.map { CleanRow(id: $0.id, name: $0.name, icon: "", info: $0.note.isEmpty ? info.text : $0.note, items: [$0]) }.sorted(using: order))
        }.sorted(using: order)
    }
    func on(_ i: Item) -> Binding<Bool> {
        Binding(get: { m.sel.contains(i.id) }, set: { if $0 { m.sel.insert(i.id) } else { m.sel.remove(i.id) } })
    }
    var body: some View {
        let rows = rows, top = max(1, rows.map(\.size).max() ?? 1)
        VStack(alignment: .leading, spacing: 8) {
            Table(of: CleanRow.self, selection: $selection, sortOrder: $order) {
                TableColumn("Nom", value: \.name, comparator: .localizedStandard) { r in
                    HStack(spacing: 7) {
                        Toggle(sources: r.items.map(on), isOn: \.self) { Text("Marca \(r.name)") }.toggleStyle(.checkbox).labelsHidden().disabled(m.busy)
                        if !r.icon.isEmpty { Image(systemName: r.icon).foregroundStyle(Ink.action).frame(width: 18) }
                        Text(r.name).fontWeight(r.icon.isEmpty ? .regular : .semibold).lineLimit(1).truncationMode(.middle)
                    }.help(r.items.count == 1 ? r.items[0].id : r.name)
                }.width(min: 180, ideal: 200)
                TableColumn("Mida", value: \.size) { r in SizeCell(size: r.size, top: top) }.width(min: 120, ideal: 130)
                TableColumn("Data de modificació", value: \.sortDate) { r in Text(fmtDate(r.modified)).foregroundStyle(.secondary).lineLimit(1) }.width(min: 110, ideal: 120)
                TableColumn("Si l'esborres", value: \.info, comparator: .localizedStandard) { r in Text(r.info).foregroundStyle(.secondary).lineLimit(1).help(r.info) }.width(min: 90, ideal: 170)
            } rows: {
                ForEach(rows) { r in
                    DisclosureTableRow(r, isExpanded: Binding(get: { open.contains(r.id) }, set: { if $0 { open.insert(r.id) } else { open.remove(r.id) } })) {
                        ForEach(r.children) { TableRow($0) }
                    }
                }
            }
            if let r = (rows + rows.flatMap(\.children)).first(where: { $0.id == selection }) {
                Label(r.info, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Línia d'estat amb l'acció en curs i registre desplegable.
struct ActivityBar: View {
    var room: CGFloat = 640   // alçada de la finestra
    @AppStorage("showLog") var open = false
    @AppStorage("logHeight") var saved = 130.0
    @State var start: Double?
    /// Sempre deixa lloc per a la taula i els botons.
    var height: Double { min(max(saved, 80), max(80, room - 400)) }
    @State var lines: [LogLine] = []
    @State var now: String?
    @State var version = -1
    static func line(_ l: LogLine) -> String { l.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).locale(Locale(identifier: "ca_ES"))) + "  " + l.text }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay {
                if open {
                    Capsule().fill(.tertiary).frame(width: 36, height: 4)
                        .frame(maxWidth: .infinity).frame(height: 14).contentShape(Rectangle())
                        .onContinuousHover { p in
                            if case .active = p { NSCursor.resizeUpDown.set() } else if start == nil { NSCursor.arrow.set() }
                        }
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { g in
                                let from = start ?? height
                                start = from
                                saved = min(max(from - g.translation.height, 80), max(80, room - 400))
                            }
                            .onEnded { _ in start = nil; NSCursor.arrow.set() })
                        .help("Arrossega per canviar l'alçada del registre")
                        .accessibilityHidden(true)
                }
            }
            HStack(spacing: 8) {
                Button { open.toggle() } label: { Label("Registre", systemImage: open ? "chevron.down" : "chevron.right") }
                    .buttonStyle(.plain).fontWeight(.medium).keyboardShortcut("l").help(open ? "Amaga el registre (⌘L)" : "Mostra el registre (⌘L)")
                if now != nil { ProgressView().controlSize(.mini) }
                Text(now ?? "Cap acció en curs").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(now ?? "")
                Spacer(minLength: 8)
                if open {
                    Button("Copia") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(lines.map(Self.line).joined(separator: "\n"), forType: .string)
                    }.disabled(lines.isEmpty)
                    Button("Buida el registre") { Trace.shared.clear() }.disabled(lines.isEmpty)
                }
            }.font(.callout).controlSize(.small).frame(height: 20)
            if open {
                ScrollViewReader { p in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(lines) { l in Text(Self.line(l)).frame(maxWidth: .infinity, alignment: .leading).id(l.id) }
                        }.font(.system(size: 11, design: .monospaced)).textSelection(.enabled).padding(8)
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: lines.last?.id) { _, id in if let id { p.scrollTo(id, anchor: .bottom) } }
                }
                .frame(height: height)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)) }
            }
        }
        .task {   // només consulta mentre la finestra és oberta
            while !Task.isCancelled {
                if let r = Trace.shared.read(since: version) { (lines, now, version) = r }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

struct Main: View {
    @ObservedObject var m: Model
    @ObservedObject var x: Explorer
    var live = true
    var openGroup: String?
    @State var ask = false
    @State var askTrash = false
    @State var room: CGFloat = 640

    var header: some View {
        HStack(spacing: 10) {
            Text("Què vols esborrar?").font(.title2.bold())
            Spacer()
            if m.users.count > 1 {
                Picker("Usuari", selection: $m.user) {
                    ForEach(m.users) { u in Text(u.uid == getuid() ? "\(u.id) (tu)" : u.id).tag(u.id) }
                }.labelsHidden().fixedSize().disabled(m.busy).help("Usuari")
                    .onChange(of: m.user) { Task { await m.switched() } }
            }
            ModePicker(m: m, x: x)
            Toggle("Simulació", isOn: $m.simulate).toggleStyle(.checkbox).disabled(m.busy).help("Mostra què s'esborraria, sense esborrar res")
            Button { Task { await m.work(nil) } } label: { Label("Torna a analitzar", systemImage: "arrow.clockwise") }
                .labelStyle(.iconOnly).disabled(m.busy).help("Torna a analitzar (⌘R)").keyboardShortcut("r")
        }
    }

    @ViewBuilder var notices: some View {
        if !m.access {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill").foregroundStyle(Ink.action)
                Text("Falta l'accés complet al disc. Activa Headroom a la configuració i torna a obrir l'app.").fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Obre la configuració…") { openDiskAccess() }
            }
            .padding(12).background(Ink.amber.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
        }
        ForEach(m.messages, id: \.self) { t in
            Label(t, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    func empty(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.title3.bold())
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
        }
    }

    @ViewBuilder var content: some View {
        if m.items.isEmpty {
            VStack(spacing: 18) {
                if m.busy {
                    ProgressView()
                    Text(m.progress != nil ? "Esborrant…" : "Analitzant…").foregroundStyle(.secondary)
                } else if !m.isMe && !m.scanned {
                    empty("Fitxers de \(m.user)", "Per analitzar-los, macOS et demanarà la contrasenya d'un administrador.")
                    Button("Analitza \(m.user)…") { Task { await m.work(nil) } }.buttonStyle(.borderedProminent).tint(Ink.action)
                } else if m.scanned {
                    empty("No hi ha res per esborrar", "Headroom no ha trobat fitxers prescindibles. Torna-hi d'aquí a uns dies.")
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            CleanTable(m: m, open: openGroup.map { ["grup:" + $0] } ?? [])
        }
    }

    @ViewBuilder var footer: some View {
        if m.progress != nil {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: Double(min(m.count, max(m.expected, 1))), total: Double(max(m.expected, 1))).tint(Ink.action)
                    Text("\(m.count.formatted()) de prop de \(m.expected.formatted()) fitxers").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                Button(m.stopping ? "Aturant…" : "Atura") { m.stop() }.disabled(m.stopping)
            }
        } else {
            HStack(spacing: 10) {
                Button("Marca-ho tot") { m.sel = Set(m.items.map(\.id)) }.disabled(m.busy || m.items.isEmpty)
                Button("Desmarca-ho tot") { m.sel = [] }.disabled(m.busy || m.sel.isEmpty)
                Spacer()
                if m.busy && !m.items.isEmpty { ProgressView().controlSize(.small) }
                if m.isMe { Button("Buida la Paperera…") { askTrash = true }.disabled(m.busy || m.simulate) }
                Button(m.simulate ? "Simula" : "Allibera espai…") { if m.simulate { m.simulateNow() } else { ask = true } }
                    .buttonStyle(.borderedProminent).tint(Ink.action).disabled(m.busy || m.sel.isEmpty)
            }.controlSize(.large)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Side(m: m, x: x)
            VStack(spacing: 12) {
                if x.volume != nil { ExplorerView(x: x, m: m) } else {
                    VStack(alignment: .leading, spacing: 14) {
                        header
                        notices
                        content.frame(maxHeight: .infinity)
                        footer.frame(minHeight: 34)
                    }
                }
                ActivityBar(room: room)
            }
            .padding(EdgeInsets(top: 34, leading: 28, bottom: 14, trailing: 24))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea()
        .frame(minWidth: 880, minHeight: 500)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in m.access = hasDiskAccess() }
        .task { if live { await x.reloadVolumes() } }
        .task { if live && m.isMe { await m.work(nil) } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in if live { Task { await x.reloadVolumes() } } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in if live { Task { await x.reloadVolumes() } } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { _ in x.cancel() }
        .onAppear { if live { NSApp.setActivationPolicy(.regular) } }
        .onDisappear { x.cancel(); if live { NSApp.setActivationPolicy(.accessory) } }
        .alert("Vols buidar tota la Paperera?", isPresented: $askTrash) {
            Button("Cancel·la", role: .cancel) {}
            Button("Buida la Paperera", role: .destructive) { Task { await m.emptyTrash() } }
        } message: { Text("S'esborrarà definitivament tot el que hi ha, inclosa la Paperera dels discos externs connectats." + (m.lock ? adminNote : "")) }
        .alert("Vols esborrar \(m.sel.count) elements de \(m.user)?", isPresented: $ask) {
            Button("Cancel·la", role: .cancel) {}
            Button("Allibera espai", role: .destructive) { Task { await m.work(m.sel) } }
        } message: {
            let risky = Set(m.items.filter { m.sel.contains($0.id) && !$0.safe }.map(\.group)).sorted()
            Text("S'esborraran definitivament fins a \(fmt(m.total))." + (risky.isEmpty ? "" : " Revisa-ho bé: has marcat elements opcionals de \(risky.joined(separator: ", "))." + (m.lock && m.isMe ? adminNote : "")))
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
    /// ⌘Q a mitja neteja: sense això, la d'un altre usuari continuaria sense poder-la aturar.
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        let m = Model.shared, x = Explorer.shared
        func erasing() -> Bool { m.progress != nil || x.progress != nil }
        guard erasing() else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Hi ha una neteja en marxa"
        alert.informativeText = "Headroom l'aturarà abans de sortir. El que ja s'ha esborrat no es pot recuperar."
        alert.addButton(withTitle: "Continua la neteja")
        alert.addButton(withTitle: "Atura i surt")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        guard erasing() else { return .terminateNow }
        if m.progress != nil { m.stop() }
        if x.progress != nil { x.stop() }
        Task { @MainActor in
            while erasing() { try? await Task.sleep(for: .milliseconds(200)) }
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        // En iniciar sessió, només la icona de la barra superior.
        let e = NSAppleEventManager.shared().currentAppleEvent
        if e?.eventID == AEEventID(kAEOpenApplication),
           e?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            DispatchQueue.main.async { NSApp.windows.filter { $0.canBecomeMain }.forEach { $0.close() } }
        }
    }
}

struct BarPanel: View {
    @ObservedObject var m: Model
    @ObservedObject var x: Explorer
    @Environment(\.openWindow) var openWindow
    @Environment(\.dismiss) var dismiss
    @State var login = SMAppService.mainApp.status == .enabled
    let total = totalSpace()
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(fmt(m.free)) lliures").font(.title2.bold())
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Ink.action.opacity(0.18))
                        Capsule().fill(Ink.action).frame(width: g.size.width * CGFloat(total - m.free) / CGFloat(total))
                    }
                }.frame(height: 8).accessibilityHidden(true)
                Text("\(fmt(total - m.free)) ocupats de \(fmt(total))").font(.callout).foregroundStyle(.secondary)
            }
            Button {
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                dismiss()
            } label: { Text("Obre Headroom").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(Ink.action).controlSize(.large)
            Toggle("Contrasenya per als elements delicats", isOn: Binding(get: { m.lock }, set: { on in Task { await m.setLock(on) } }))
                .toggleStyle(.checkbox).disabled(m.busy || x.progress != nil)
                .help("Demana un administrador abans d'esborrar la Paperera o res que no vingui marcat per defecte")
            HStack {
                Toggle("Obre en iniciar sessió", isOn: Binding(get: { login }, set: { on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { m.messages = ["No s'ha pogut canviar l'inici automàtic: \(error.localizedDescription)"] }
                    login = SMAppService.mainApp.status == .enabled
                    if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                })).toggleStyle(.checkbox)
                Spacer()
                Button("Surt") { NSApp.terminate(nil) }.disabled(m.busy || x.progress != nil)
            }
        }.padding(16).frame(width: 290)
    }
}

struct Headroom: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject var m = Model.shared
    @StateObject var x = Explorer.shared
    let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    var body: some Scene {
        Window("Headroom", id: "main") { Main(m: m, x: x) }
            .windowStyle(.hiddenTitleBar).defaultSize(width: 1060, height: 640)
        MenuBarExtra { BarPanel(m: m, x: x) } label: {
            Label("\(m.free / 1_000_000_000) GB", systemImage: "internaldrive").labelStyle(.titleAndIcon)
                .onReceive(tick) { _ in m.free = freeSpace() }
        }.menuBarExtraStyle(.window)
    }
}

#if SNAPSHOT
@MainActor func snapshots(_ dir: String) {
    _ = NSApplication.shared
    func shot(_ v: some View, _ size: NSSize, dark: Bool, _ name: String) {
        let w = NSWindow(contentRect: NSRect(origin: .init(x: -5000, y: -5000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let h = NSHostingView(rootView: v); h.frame = NSRect(origin: .zero, size: size)
        w.contentView = h; w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let r = h.bitmapImageRepForCachingDisplay(in: h.bounds)!
        h.cacheDisplay(in: h.bounds, to: r)
        try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        w.orderOut(nil)
    }
    func item(_ g: String, _ n: String, _ s: Int64, _ safe: Bool = true, _ note: String = "") -> Item {
        Item(id: g + n, group: g, name: n, kind: .path(URL(fileURLWithPath: "/inexistent")), size: s, safe: safe, note: note, modified: .now)
    }
    let a = Model(), x = Explorer()
    let vol = Volume(url: URL(fileURLWithPath: "/"), name: "Disc extern")
    x.volumes = [vol]
    a.users = [Account(id: NSUserName(), uid: getuid())]
    a.items = [item("Memòries cau", "Safari · com.apple.Safari", 1_670_000_000), item("Memòries cau", "com.google.antigravity", 386_000_000),
               item("Memòries cau", "Homebrew", 42_000_000), item("Chrome", "Components descarregats", 1_260_000_000, true, "es tornen a baixar"),
               item("Chrome", "Veu per a subtítols", 1_060_000_000, false, "es torna a baixar si cal"), item("Xcode", "Compilador clang", 323_000_000),
               item("Simuladors", "iOS 27.2 (24B8117)", 8_320_000_000, false), item("Paperera", "Untitled Project", 53_000, false, "irrecuperable")]
    a.sel = Set(a.items.filter(\.safe).map(\.id)); a.scanned = true; a.access = true
    let size = NSSize(width: 1060, height: 640)
    shot(Main(m: a, x: x, live: false, openGroup: "Chrome"), size, dark: false, "clar")
    shot(Main(m: a, x: x, live: false, openGroup: "Chrome"), size, dark: true, "fosc")
    shot(BarPanel(m: a, x: x), NSSize(width: 290, height: 220), dark: false, "menu")
    x.volume = vol; x.dir = vol.url.appendingPathComponent("Arxiu")
    x.entries = [("Vídeos", 412_000_000_000), ("Fotos", 233_000_000_000), ("Projectes", 88_000_000_000), ("Música", 41_000_000_000)].map { Entry(url: x.dir!.appendingPathComponent($0.0), isDir: true, size: $0.1) }
        + [Entry(url: x.dir!.appendingPathComponent("copia.zip"), isDir: false, size: 12_000_000_000), Entry(url: x.dir!.appendingPathComponent("Documents"), isDir: true)]
    x.scanning = true; x.trashState = .ready; x.trash = [item("Paperera", "antic", 2_400_000_000, false)]
    shot(Main(m: a, x: x, live: false), size, dark: false, "extern")
    UserDefaults.standard.register(defaults: ["showLog": true])
    trace("Analitza els fitxers de mostra"); trace("Omet ~/Library/Caches/Exemple: l'app és oberta")
    trace("Esborra ~/Library/Caches/Homebrew (fins a 42 MB)"); trace("  Esborrat: Homebrew"); doing("Mesura /Users/Shared")
    x.volume = .system; x.dir = Volume.system.url.appendingPathComponent("Users")
    shot(Main(m: a, x: x, live: false), NSSize(width: 960, height: 560), dark: true, "sistema")
    shot(Main(m: a, x: x, live: false), NSSize(width: 880, height: 530), dark: false, "minim")
    x.volume = nil
    shot(Main(m: a, x: x, live: false), NSSize(width: 880, height: 530), dark: false, "minim-neteja")
    a.access = false; a.messages = ["Chrome és obert: tanca'l i torna a analitzar per incloure'n els fitxers."]
    a.busy = true; a.count = 12_345; a.expected = 40_000; a.progress = Progress(dir: URL(fileURLWithPath: "/inexistent"))
    shot(Main(m: a, x: x, live: false), NSSize(width: 960, height: 560), dark: false, "progres")
}
#endif
