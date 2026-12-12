import AppKit
import SSHCore
import SwiftUI

@main
struct ShellDockApp: App {
    init() {
        // Started as a plain SwiftPM executable: make it a regular foreground app.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }
    var body: some Scene {
        WindowGroup("ShellDock") { ContentView().frame(minWidth: 900, minHeight: 560) }
            .defaultSize(width: 1100, height: 760)
        WindowGroup("Remote", id: "remote", for: RemoteTarget.self) { $t in
            // A window restored without a usable target (e.g. from an older version) closes itself.
            if let t, !t.alias.isEmpty { RemoteView(target: t) } else { SelfClosingView() }
        }
        .defaultSize(width: 1000, height: 720)
    }
}

final class Store: ObservableObject {
    let dir = SSHPaths.dir
    var keyStore: KeyStore { KeyStore(dir: dir) }
    @Published var keys: [SSHKey] = []
    @Published var config = SSHConfig(text: "")
    @Published var known: [KnownHost] = []
    @Published var message: String?

    init() { reload() }

    func reload() {
        keys = keyStore.list()
        config = ConfigFile.load(dir: dir)
        known = KnownHosts.unaliased(KnownHosts.load(dir: dir), config: config.hosts)
    }

    /// Runs an action, reloads, and shows errors in an alert. Returns true on success.
    @discardableResult
    func run(_ action: () throws -> Void) -> Bool {
        do { try action(); reload(); return true } catch { message = error.localizedDescription; reload(); return false }
    }

    func saveConfig(_ c: SSHConfig) -> Bool { run { try ConfigFile.save(c, dir: dir) } }

    /// "~/.ssh/name" for the real ~/.ssh, full path when running on a copy.
    func identityPath(_ k: SSHKey) -> String {
        dir == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh") ? "~/.ssh/" + k.name : dir.appendingPathComponent(k.name).path
    }

    /// Config aliases whose IdentityFile points at this key.
    func hostsUsing(_ k: SSHKey) -> [String] {
        config.hosts.filter { !$0.identityFile.isEmpty && ($0.identityFile as NSString).lastPathComponent == k.name }.map(\.alias)
    }
}

func copyToClipboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

struct ContentView: View {
    @StateObject var store = Store()
    var body: some View {
        VStack(spacing: 0) {
            TabView {
                MonitorView().tabItem { Label("Monitor", systemImage: "gauge.with.dots.needle.33percent") }
                KeysView().tabItem { Label("Kunci", systemImage: "key") }
                HostsView().tabItem { Label("Server", systemImage: "server.rack") }
                ScriptView().tabItem { Label("Script Server", systemImage: "terminal") }
            }
            .padding()
            Divider()
            HStack {
                Text("Folder: \(store.dir.path)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Button("Muat Ulang") { store.reload() }.keyboardShortcut("r")
            }
            .padding(.horizontal).padding(.vertical, 6)
        }
        .environmentObject(store)
        .alert("Gagal", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") {}
        } message: { Text(store.message ?? "") }
    }
}

// MARK: - Kunci

struct KeysView: View {
    @EnvironmentObject var store: Store
    @State private var selection: SSHKey.ID?
    @State private var sheet: KeySheet?
    @State private var confirmDelete = false

    enum KeySheet: Identifiable { case generate, importKey, edit(SSHKey); var id: String { "\(self)" } }
    var selected: SSHKey? { store.keys.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading) {
            Table(store.keys, selection: $selection) {
                TableColumn("Nama File", value: \.name)
                TableColumn("Tipe") { Text("\($0.type) \($0.bits)") }.width(90)
                TableColumn("Fingerprint") { Text($0.fingerprint).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
                TableColumn("Komentar / Alias", value: \.comment)
                TableColumn("Private") { Text($0.privURL == nil ? "—" : "ada") }.width(55)
                TableColumn("Passphrase") { k in Text(k.privURL == nil ? "—" : k.encrypted.map { $0 ? "ada" : "tanpa" } ?? "?") }.width(75)
            }
            HStack {
                Button("Generate Baru…") { sheet = .generate }
                Button("Import Public Key…") { sheet = .importKey }
                Button("Edit Kunci…") { selected.map { sheet = .edit($0) } }.disabled(selected == nil)
                Button("Salin Public Key") { selected.map { copyToClipboard($0.publicLine) } }.disabled(selected == nil)
                Spacer()
                Button("Hapus…", role: .destructive) { confirmDelete = true }.disabled(selected == nil)
            }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .generate: GenerateSheet()
            case .importKey: ImportSheet()
            case .edit(let k): EditKeySheet(key: k, name: k.name, comment: k.comment)
            }
        }
        .confirmationDialog("Hapus kunci \(selected?.name ?? "")?", isPresented: $confirmDelete, presenting: selected) { k in
            Button("Pindahkan ke Trash", role: .destructive) { store.run { try store.keyStore.trash(k) } }
        } message: { k in
            let files = [k.name + ".pub", k.privURL == nil ? nil : k.name].compactMap { $0 }.joined(separator: " dan ")
            let used = store.hostsUsing(k)
            Text("\(files) akan dipindah ke Trash (bisa dikembalikan dari Trash)."
                + (used.isEmpty ? "" : "\n\nPerhatian: dipakai sebagai IdentityFile oleh: \(used.joined(separator: ", "))."))
        }
    }
}

struct GenerateSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var name = "id_ed25519"
    @State private var comment = NSUserName() + "@" + (Host.current().localizedName ?? "mac")
    @State private var pass = ""
    @State private var pass2 = ""

    var body: some View {
        Form {
            Text("Generate kunci ed25519 baru").font(.headline)
            TextField("Nama file", text: $name)
            TextField("Komentar / alias", text: $comment)
            SecureField("Passphrase (opsional)", text: $pass)
            SecureField("Ulangi passphrase", text: $pass2)
            Text("Passphrase bukan password server: ini pengunci file kunci di Mac ini, ditanya setiap kali kunci dipakai. Kosongkan kalau tidak perlu.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if pass != pass2 { Text("Passphrase tidak sama.").foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Batal", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Generate") {
                    if store.run({ try store.keyStore.generate(name: name, comment: comment, passphrase: pass) }) { dismiss() }
                }
                .keyboardShortcut(.defaultAction).disabled(name.isEmpty || pass != pass2)
            }
        }
        .padding().frame(width: 440)
    }
}

struct ImportSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var text = ""

    var body: some View {
        Form {
            Text("Import public key").font(.headline)
            TextField("Nama file (tanpa .pub)", text: $name)
            Text("Tempel satu baris public key (ssh-ed25519 AAAA… komentar):").font(.caption)
            TextEditor(text: $text).font(.system(.body, design: .monospaced)).frame(height: 110).border(.separator)
            HStack {
                Spacer()
                Button("Batal", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Simpan") { if store.run({ try store.keyStore.importPublic(name: name, text: text) }) { dismiss() } }
                    .keyboardShortcut(.defaultAction).disabled(name.isEmpty || text.isEmpty)
            }
        }
        .padding().frame(width: 520)
    }
}

struct EditKeySheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let key: SSHKey
    @State var name: String
    @State var comment: String
    @State private var changePass = false
    @State private var oldPass = ""
    @State private var newPass = ""
    @State private var newPass2 = ""

    var used: [String] { store.hostsUsing(key) }

    var body: some View {
        Form {
            Text("Edit kunci \(key.name)").font(.headline)
            TextField("Nama file", text: $name)
            if name != key.name, !used.isEmpty {
                Text("IdentityFile di host \(used.joined(separator: ", ")) ikut diganti (config di-backup dulu).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Komentar / alias", text: $comment)
            if key.privURL != nil {
                Toggle(key.encrypted == true ? "Ganti / hapus passphrase" : "Pasang passphrase", isOn: $changePass)
                if changePass {
                    if key.encrypted == true { SecureField("Passphrase lama", text: $oldPass) }
                    SecureField("Passphrase baru", text: $newPass)
                    SecureField("Ulangi baru", text: $newPass2)
                    Text("Kosongkan passphrase baru untuk menghapus passphrase.").font(.caption).foregroundStyle(.secondary)
                    if newPass != newPass2 { Text("Passphrase baru tidak sama.").foregroundStyle(.red) }
                }
            }
            HStack {
                Spacer()
                Button("Batal", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Simpan") { if store.run(save) { dismiss() } }
                    .keyboardShortcut(.defaultAction).disabled(name.isEmpty || (changePass && newPass != newPass2))
            }
        }
        .padding().frame(width: 520)
    }

    /// Passphrase first, then comment, rename last (it moves the files).
    func save() throws {
        let ks = store.keyStore
        if changePass { try ks.changePassphrase(key, old: oldPass, new: newPass) }
        if comment != key.comment { try ks.setComment(key, comment) }
        if name != key.name {
            try ks.rename(key, to: name)
            var c = store.config
            c.renameIdentityFile(key.name, to: name)
            if c != store.config { try ConfigFile.save(c, dir: store.dir) }
        }
    }
}

// MARK: - Server

struct HostsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow
    @State private var selection: HostEntry.ID?
    @State private var editing: HostEdit?
    @State private var confirmDelete = false

    struct HostEdit: Identifiable { var entry: HostEntry; var original: String?; var id: String { original ?? "+" + entry.alias } }
    var selected: HostEntry? { store.config.hosts.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading) {
            Text("Host di ~/.ssh/config").font(.headline)
            Table(store.config.hosts, selection: $selection) {
                TableColumn("Alias (Host)", value: \.alias)
                TableColumn("HostName", value: \.hostName)
                TableColumn("User", value: \.user).width(90)
                TableColumn("Port", value: \.port).width(60)
                TableColumn("IdentityFile", value: \.identityFile)
                TableColumn("Buka") { h in OpenButtons(alias: h.alias) }.width(80)
            }
            .contextMenu(forSelectionType: HostEntry.ID.self) { _ in } primaryAction: { ids in
                ids.first.map { openWindow(id: "remote", value: RemoteTarget(alias: $0, mode: .both)) }
            }
            HStack {
                Button("Tambah…") { editing = HostEdit(entry: HostEntry(alias: ""), original: nil) }
                Button("Edit…") { selected.map { editing = HostEdit(entry: $0, original: $0.alias) } }.disabled(selected == nil)
                Button("Salin perintah ssh") { selected.map { copyToClipboard("ssh " + $0.alias) } }.disabled(selected == nil)
                Spacer()
                Button("Hapus…", role: .destructive) { confirmDelete = true }.disabled(selected == nil)
            }
            Divider().padding(.vertical, 6)
            Text("Dari known_hosts, belum punya alias (\(store.known.count))").font(.headline)
            List(store.known) { k in
                HStack {
                    Text(k.port == "22" ? k.host : "\(k.host)  port \(k.port)").font(.system(.body, design: .monospaced))
                    Spacer()
                    Button("Jadikan alias…") {
                        editing = HostEdit(entry: HostEntry(alias: "", hostName: k.host, port: k.port == "22" ? "" : k.port), original: nil)
                    }
                }
            }
            .frame(minHeight: 120)
        }
        .sheet(item: $editing) { HostSheet(entry: $0.entry, original: $0.original) }
        .confirmationDialog("Hapus host \(selected?.alias ?? "")?", isPresented: $confirmDelete, presenting: selected) { h in
            Button("Hapus dari config", role: .destructive) {
                var c = store.config; c.remove(alias: h.alias); _ = store.saveConfig(c)
            }
        } message: { _ in Text("Backup ~/.ssh/config dibuat dulu (config.bak-…).") }
    }
}

struct HostSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var entry: HostEntry
    let original: String?

    var error: String? {
        if let e = entry.validationError() { return e }
        if entry.alias != original, store.config.hosts.contains(where: { $0.alias == entry.alias }) { return "Alias \(entry.alias) sudah ada." }
        return nil
    }

    var body: some View {
        Form {
            Text(original == nil ? "Tambah host" : "Edit host \(original!)").font(.headline)
            TextField("Alias (Host)", text: $entry.alias)
            TextField("HostName (IP / domain)", text: $entry.hostName)
            TextField("User", text: $entry.user)
            TextField("Port (kosong = 22)", text: $entry.port)
            HStack {
                TextField("IdentityFile", text: $entry.identityFile)
                Menu("Pilih kunci") {
                    Button("(tidak ada)") { entry.identityFile = "" }
                    ForEach(store.keys.filter { $0.privURL != nil }) { k in
                        Button(k.name + (k.comment.isEmpty ? "" : "  — " + k.comment)) { entry.identityFile = store.identityPath(k) }
                    }
                }
                .fixedSize()
            }
            if let error, !entry.alias.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Batal", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Simpan") {
                    var c = store.config; c.upsert(entry, replacing: original)
                    if store.saveConfig(c) { dismiss() }
                }
                .keyboardShortcut(.defaultAction).disabled(error != nil)
            }
        }
        .padding().frame(width: 480)
    }
}

// MARK: - Script

struct ScriptView: View {
    @EnvironmentObject var store: Store
    @State private var keyName = ""
    @State private var user = ""
    @State private var remove = false
    @State private var copied = false

    var key: SSHKey? { store.keys.first { $0.name == keyName } ?? store.keys.first }
    var script: String {
        guard let key else { return "# Belum ada public key." }
        guard ServerScript.validUser(user) else { return "# Nama user tidak valid." }
        return remove ? ServerScript.remove(key, user: user) : ServerScript.add(key, user: user)
    }

    var body: some View {
        VStack(alignment: .leading) {
            Form {
                Picker("Public key", selection: Binding(get: { key?.name ?? "" }, set: { keyName = $0 })) {
                    ForEach(store.keys) { Text($0.name + ($0.comment.isEmpty ? "" : "  — " + $0.comment)).tag($0.name) }
                }
                TextField("User di server (kosong = user yang menjalankan script)", text: $user)
                Picker("Aksi", selection: $remove) {
                    Text("Tambah ke authorized_keys").tag(false)
                    Text("Cabut dari authorized_keys").tag(true)
                }
                .pickerStyle(.segmented)
            }
            ScrollView {
                Text(script).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor)).border(.separator)
            HStack {
                Text("Tempel & jalankan sendiri di server (mis. lewat sesi ssh). App ini tidak menjalankan apa pun di server.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "Tersalin ✓" : "Salin ke Clipboard") {
                    copyToClipboard(script); copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(key == nil || !ServerScript.validUser(user))
            }
        }
    }
}
