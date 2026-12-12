import SwiftUI

struct Oops: LocalizedError { let errorDescription: String? }
let docs = URL.documentsDirectory

func extract(_ src: URL, password: String) throws {
    setlocale(LC_CTYPE, "en_US.UTF-8")
    let a = archive_read_new()!, w = archive_write_disk_new()!
    defer { archive_read_free(a); archive_write_free(w) }
    archive_read_support_filter_all(a)
    archive_read_support_format_all(a)
    archive_read_support_format_raw(a)
    if !password.isEmpty { archive_read_add_passphrase(a, password) }
    archive_write_disk_set_options(w, 0x0004)

    func check(_ r: Int32, _ h: OpaquePointer) throws {
        if r >= -20 { return }
        var msg = "Archivio non valido"
        if let s = archive_error_string(h) { msg = String(cString: s) }
        throw Oops(errorDescription: msg)
    }
    try check(archive_read_open_filename(a, src.path, 65536), a)

    let base = src.deletingPathExtension().lastPathComponent
    var dest = docs.appending(path: base)
    var n = 2
    while FileManager.default.fileExists(atPath: dest.path) {
        dest = docs.appending(path: "\(base) \(n)"); n += 1
    }
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    do {
        var entry: OpaquePointer?
        while true {
            let r = archive_read_next_header(a, &entry)
            if r == 1 { break }
            try check(r, a)
            guard let e = entry else { break }
            // solo file e cartelle: i link vengono saltati per sicurezza
            let type = archive_entry_filetype(e) & 0o170000
            guard type == 0o100000 || type == 0o040000 else { continue }
            guard let c = archive_entry_pathname_utf8(e) ?? archive_entry_pathname(e) else { continue }
            var name = String(cString: c)
            if archive_format(a) == 0x90000 {
                if archive_filter_code(a, 0) == 0 { throw Oops(errorDescription: "Formato non riconosciuto") }
                name = base
            }
            let parts = name.split(separator: "/").filter { $0 != "." }
            if parts.isEmpty || parts.contains("..") { continue }
            archive_entry_set_pathname(e, dest.path + "/" + parts.joined(separator: "/"))
            archive_entry_set_perm(e, type == 0o040000 ? 0o755 : 0o644)
            try check(archive_write_header(w, e), w)
            var buf: UnsafeRawPointer?
            var size = 0
            var off: Int64 = 0
            while true {
                let d = archive_read_data_block(a, &buf, &size, &off)
                if d == 1 { break }
                try check(d, a)
                if archive_write_data_block(w, buf, size, off) < 0 { try check(-30, w) }
            }
            try check(archive_write_finish_entry(w), w)
        }
    } catch {
        try? FileManager.default.removeItem(at: dest)
        throw error
    }
}

@main struct EstrattoreApp: App {
    var body: some Scene { WindowGroup { RootView() } }
}

struct RootView: View {
    @State private var importing = false
    @State private var busy = false
    @State private var password = ""
    @State private var message: String?
    @State private var reload = 0

    var body: some View {
        NavigationStack {
            Folder(url: docs, reload: reload)
                .navigationDestination(for: URL.self) { Folder(url: $0, reload: 0) }
                .safeAreaInset(edge: .bottom) {
                    VStack {
                        SecureField("Password (solo ZIP)", text: $password).textFieldStyle(.roundedBorder)
                        Button { importing = true } label: {
                            Label("Apri archivio", systemImage: "doc.zipper").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(busy)
                    }
                    .padding().background(.bar)
                }
        }
        .overlay { if busy { ProgressView("Estrazione…").padding().background(.regularMaterial) } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) {
            if case .success(let u) = $0 { run(u) }
        }
        .onOpenURL { run($0) }
        .alert("Estrazione fallita", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
        } message: { Text(message ?? "") }
    }

    func run(_ url: URL) {
        guard !busy else { return }
        busy = true
        let pw = password
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            do { try await Task.detached { try extract(url, password: pw) }.value }
            catch { message = error.localizedDescription }
            if scoped { url.stopAccessingSecurityScopedResource() }
            busy = false
            reload += 1
        }
    }
}

struct Folder: View {
    let url: URL
    let reload: Int
    @State private var items: [URL] = []

    var body: some View {
        List {
            ForEach(items, id: \.self) { item in
                if item.hasDirectoryPath {
                    NavigationLink(value: item) { Label(item.lastPathComponent, systemImage: "folder") }
                } else {
                    ShareLink(item: item) { Label(item.lastPathComponent, systemImage: "doc") }
                }
            }
            .onDelete { set in
                set.forEach { try? FileManager.default.removeItem(at: items[$0]) }
                load()
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("Nessun file", systemImage: "archivebox", description: Text("Apri un archivio per estrarlo."))
            }
        }
        .navigationTitle(url == docs ? "Estrattore" : url.lastPathComponent)
        .onAppear(perform: load)
        .onChange(of: reload) { load() }
    }

    func load() {
        let all = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        items = all.filter { $0.lastPathComponent != "Inbox" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
