import AppKit
import SSHCore
import SwiftTerm
import SwiftUI

enum RemoteMode: String, Codable, CaseIterable {
    case ssh, sftp, both

    var title: String { ["ssh": "SSH", "sftp": "SFTP", "both": "SSH & SFTP"][rawValue]! }
    var icon: String { ["ssh": "terminal", "sftp": "folder", "both": "rectangle.split.1x2"][rawValue]! }
    var help: String { ["ssh": "Buka terminal SSH", "sftp": "Buka file browser SFTP", "both": "Buka terminal + file browser"][rawValue]! }
}

struct RemoteTarget: Hashable, Codable {
    var alias: String
    var mode: RemoteMode
}

struct SelfClosingView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Color.clear.frame(width: 1, height: 1).onAppear { dismiss() } }
}

/// Icon buttons that open a host in each mode.
struct OpenButtons: View {
    @Environment(\.openWindow) private var openWindow
    let alias: String
    var body: some View {
        HStack(spacing: 4) {
            ForEach(RemoteMode.allCases, id: \.self) { m in
                Button { openWindow(id: "remote", value: RemoteTarget(alias: alias, mode: m)) } label: {
                    Image(systemName: m.icon).font(.system(size: 15)).frame(width: 24, height: 22)
                }
                .help(m.help)
                .accessibilityLabel(m.help)
            }
        }
        .buttonStyle(.borderless)
    }
}

/// One window per host. Terminal and SFTP share one connection (ControlMaster).
struct RemoteView: View {
    let target: RemoteTarget
    @StateObject private var model: SFTPModel
    @State private var termGeneration = 0
    @State private var termEnded = false

    init(target: RemoteTarget) {
        self.target = target
        _model = StateObject(wrappedValue: SFTPModel(session: RemoteSession(alias: target.alias)))
    }

    var connected: Bool { !model.cwd.isEmpty }

    var body: some View {
        Group {
            switch target.mode {
            case .ssh:
                terminal(model.session.terminalArgs)
            case .both:
                VSplitView {
                    browser.frame(minHeight: 220)
                    terminal(model.session.terminalArgs).frame(minHeight: 180)
                }
            case .sftp:
                VStack(spacing: 0) {
                    browser
                    // Login-only ssh (-N): visible until sftp is connected, kept alive afterwards as the shared connection.
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Login untuk SFTP (jawab passphrase / konfirmasi host di sini)").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
                        terminal(model.session.loginArgs)
                    }
                    .frame(height: connected && !termEnded ? 0 : 170)
                    .opacity(connected && !termEnded ? 0 : 1)
                }
            }
        }
        .navigationTitle("\(target.alias) — \(target.mode.title)")
        .frame(minWidth: target.mode == .ssh ? 640 : 860, minHeight: target.mode == .ssh ? 420 : 560)
        .task { if target.mode != .ssh { await model.connect() } }
        .onDisappear { model.session.closeMaster() }
    }

    var browser: some View {
        SFTPBrowser(model: model).padding([.horizontal, .top], 10).padding(.bottom, 4)
    }

    func terminal(_ args: [String]) -> some View {
        ZStack(alignment: .topTrailing) {
            TerminalPane(args: args) { termEnded = true }.id(termGeneration)
            if termEnded {
                Button("Sambung ulang") { termEnded = false; termGeneration += 1 }.padding(8)
            }
        }
    }
}

@MainActor
final class SFTPModel: ObservableObject {
    let session: RemoteSession
    @Published var cwd = ""
    @Published var files: [RemoteFile] = []
    @Published var busy = false
    @Published var status = ""
    @Published var error: String?

    init(session: RemoteSession) { self.session = session }

    /// Retries until the terminal below has logged in (passphrase, host key) — sftp itself never prompts.
    func connect() async {
        for _ in 0..<150 {
            if await load(nil) { return }
            error = "Menunggu login — selesaikan login di terminal di bawah. (\(error ?? ""))"
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
        }
    }

    @discardableResult
    func load(_ path: String?) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            let out = try await session.sftp((path.map { ["cd " + SFTP.q($0)] } ?? []) + ["pwd", "ls -la"])
            cwd = SFTP.parsePwd(out) ?? cwd
            files = SFTP.parseList(out)
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func perform(_ commands: [String], done: String) async {
        busy = true
        status = "Memproses…"
        do {
            _ = try await session.sftp(["cd " + SFTP.q(cwd)] + commands)
            status = done
            error = nil
        } catch {
            status = ""
            self.error = error.localizedDescription
        }
        busy = false
        await load(cwd)
    }

    func upload(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        await perform(urls.map { "put -r " + SFTP.q($0.path) }, done: "Upload selesai: \(urls.map(\.lastPathComponent).joined(separator: ", "))")
    }

    func download(_ files: [RemoteFile], to dir: URL) async {
        await perform(["lcd " + SFTP.q(dir.path)] + files.map { "get -r " + SFTP.q($0.name) },
                      done: "Tersimpan di \(dir.path)")
    }

    func delete(_ files: [RemoteFile]) async {
        // shortcut: folders go through rmdir, so they must be empty; recursive delete needs the terminal (rm -r).
        await perform(files.map { ($0.isDir ? "rmdir " : "rm ") + SFTP.q($0.name) }, done: "Terhapus: \(files.map(\.name).joined(separator: ", "))")
    }
}

struct SFTPBrowser: View {
    @ObservedObject var model: SFTPModel
    @State private var selection = Set<RemoteFile.ID>()
    @State private var pathField = ""
    @State private var prompt: NamePrompt?
    @State private var confirmDelete = false

    struct NamePrompt: Identifiable {
        let title: String
        var text: String
        let action: (String) -> Void
        var id: String { title }
    }

    var selected: [RemoteFile] { model.files.filter { selection.contains($0.id) && $0.name != ".." } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { open(".."); } label: { Image(systemName: "arrow.up") }.help("Folder induk")
                TextField("Path", text: $pathField).onSubmit { Task { await model.load(pathField) } }
                Button { Task { await model.load(model.cwd) } } label: { Image(systemName: "arrow.clockwise") }.help("Muat ulang")
                if model.busy { ProgressView().controlSize(.small) }
            }
            Table(model.files, selection: $selection) {
                TableColumn("Nama") { f in
                    Label(f.name, systemImage: f.name == ".." ? "arrow.turn.left.up" : f.isDir ? "folder.fill" : f.isLink ? "link" : "doc")
                }
                TableColumn("Ukuran") { f in Text(f.isDir ? "—" : ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file)) }.width(80)
                TableColumn("Diubah", value: \.modified).width(110)
                TableColumn("Izin", value: \.perms).width(95)
            }
            .contextMenu(forSelectionType: RemoteFile.ID.self) { ids in
                if !ids.isEmpty {
                    Button("Download…") { selection = ids; download() }
                    Button("Rename…") { selection = ids; rename() }.disabled(ids.count != 1)
                    Divider()
                    Button("Hapus…") { selection = ids; confirmDelete = true }
                }
            } primaryAction: { ids in
                if ids.count == 1, let f = model.files.first(where: { $0.id == ids.first }) {
                    if f.isDir || f.isLink { open(f.name) } else { selection = ids; download() }
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                Task { await model.upload(urls) }
                return true
            }
            HStack {
                Button("Upload…") { upload() }
                Button("Download…") { download() }.disabled(selected.isEmpty)
                Button("Folder Baru…") {
                    prompt = NamePrompt(title: "Folder baru", text: "") { n in Task { await model.perform(["mkdir " + SFTP.q(n)], done: "Folder \(n) dibuat") } }
                }
                Button("Rename…") { rename() }.disabled(selected.count != 1)
                Spacer()
                Button("Hapus…", role: .destructive) { confirmDelete = true }.disabled(selected.isEmpty)
            }
            .disabled(model.cwd.isEmpty)
            Text(model.error ?? (model.status.isEmpty ? "Tarik file dari Finder ke daftar untuk upload. Klik dobel folder untuk masuk." : model.status))
                .font(.caption).foregroundStyle(model.error == nil ? Color.secondary : Color.red).lineLimit(2).textSelection(.enabled)
        }
        .onChange(of: model.cwd) { _, new in pathField = new; selection = [] }
        .sheet(item: $prompt) { p in NamePromptSheet(prompt: p) }
        .confirmationDialog("Hapus \(selected.count) item di server?", isPresented: $confirmDelete) {
            Button("Hapus permanen", role: .destructive) { let s = selected; Task { await model.delete(s) } }
        } message: {
            Text(selected.map(\.name).joined(separator: ", ") + "\n\nTidak bisa dikembalikan. Folder harus kosong.")
        }
    }

    func open(_ name: String) { Task { await model.load(SFTP.join(model.cwd, name)) } }

    func rename() {
        guard let f = selected.first else { return }
        prompt = NamePrompt(title: "Rename \(f.name)", text: f.name) { n in
            Task { await model.perform(["rename " + SFTP.q(f.name) + " " + SFTP.q(n)], done: "\(f.name) → \(n)") }
        }
    }

    func upload() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        if panel.runModal() == .OK { let urls = panel.urls; Task { await model.upload(urls) } }
    }

    func download() {
        let files = selected
        guard !files.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.prompt = "Simpan di sini"
        if panel.runModal() == .OK, let dir = panel.url { Task { await model.download(files, to: dir) } }
    }
}

struct NamePromptSheet: View {
    @Environment(\.dismiss) var dismiss
    let prompt: SFTPBrowser.NamePrompt
    @State private var text = ""

    var invalid: Bool { text.isEmpty || text.contains("/") || text.contains("\n") || text == "." || text == ".." }

    var body: some View {
        Form {
            Text(prompt.title).font(.headline)
            TextField("Nama", text: $text)
            HStack {
                Spacer()
                Button("Batal", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("OK") { prompt.action(text); dismiss() }.keyboardShortcut(.defaultAction).disabled(invalid)
            }
        }
        .padding().frame(width: 380)
        .onAppear { text = prompt.text }
    }
}

/// Runs /usr/bin/ssh in a real pty, so passphrase, password and host-key prompts work as in Terminal.
struct TerminalPane: NSViewRepresentable {
    let args: [String]
    let onExit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onExit: onExit) }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let t = LocalProcessTerminalView(frame: .zero)
        t.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        t.processDelegate = context.coordinator
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        t.startProcess(executable: "/usr/bin/ssh", args: args, environment: env.map { "\($0.key)=\($0.value)" }, execName: "ssh")
        DispatchQueue.main.async { t.window?.makeFirstResponder(t) }
        return t
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {}

    static func dismantleNSView(_ nsView: LocalProcessTerminalView, coordinator: Coordinator) { nsView.terminate() }

    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        let onExit: () -> Void
        init(onExit: @escaping () -> Void) { self.onExit = onExit }
        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func processTerminated(source: TerminalView, exitCode: Int32?) { DispatchQueue.main.async(execute: onExit) }
    }
}
