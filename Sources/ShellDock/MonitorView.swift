import SSHCore
import SwiftUI

/// Status colors (fixed palette); always shown with an icon + label, never color alone.
enum StatusColor {
    static let good = Color(red: 0.039, green: 0.675, blue: 0.137)      // #0aac23
    static let warning = Color(red: 0.984, green: 0.702, blue: 0.082)   // #fbb315
    static let critical = Color(red: 0.863, green: 0.235, blue: 0.239)  // #dc3c3d
}

@MainActor
final class MonitorModel: ObservableObject {
    enum State {
        case loading, ok(ServerStats), offline(String), needsLogin, unsupported(String)
    }
    @Published var states: [String: State] = [:]
    @Published var updated: Date?

    func refresh(_ aliases: [String]) async {
        for a in aliases where states[a] == nil { states[a] = .loading }
        await withTaskGroup(of: (String, State).self) { g in
            for a in aliases {
                g.addTask {
                    do { return (a, .ok(try await RemoteSession(alias: a).stats())) } catch {
                        let m = error.localizedDescription
                        if m.contains("Permission denied") || m.contains("passphrase") { return (a, .needsLogin) }
                        if m.contains("Monitoring hanya") { return (a, .unsupported(m)) }
                        return (a, .offline(m.split(separator: "\n").last.map(String.init) ?? m))
                    }
                }
            }
            for await (a, s) in g { states[a] = s }
        }
        updated = Date()
    }
}

struct MonitorView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = MonitorModel()

    /// Concrete aliases only: patterns like `*` are not servers.
    var aliases: [String] {
        store.config.hosts.map(\.alias).filter { !$0.contains(where: { "*?! ".contains($0) }) }
    }

    func count(_ match: (MonitorModel.State) -> Bool) -> Int { aliases.filter { model.states[$0].map(match) ?? false }.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Tile(title: "Total", icon: "server.rack", value: aliases.count, color: .secondary)
                    Tile(title: "Online", icon: "checkmark.circle.fill", value: count { if case .ok = $0 { return true }; return false }, color: StatusColor.good)
                    Tile(title: "Offline", icon: "xmark.circle.fill", value: count { if case .offline = $0 { return true }; return false }, color: StatusColor.critical)
                    Tile(title: "Perlu login", icon: "lock.fill", value: count { if case .needsLogin = $0 { return true }; return false }, color: StatusColor.warning)
                }
                HStack {
                    Text(model.updated.map { "Diperbarui \($0.formatted(date: .omitted, time: .standard)) · otomatis tiap 5 detik" } ?? "Mengambil data…")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { Task { await model.refresh(aliases) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                }
                if aliases.isEmpty {
                    Text("Belum ada host di ~/.ssh/config. Tambahkan di tab Server.").foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(aliases, id: \.self) { a in
                        ServerCard(alias: a, host: store.config.hosts.first { $0.alias == a }, state: model.states[a] ?? .loading)
                    }
                }
            }
            .padding(4)
        }
        .task(id: aliases) {
            while !Task.isCancelled {
                await model.refresh(aliases)
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}

struct Tile: View {
    let title: String, icon: String, value: Int, color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label { Text(title) } icon: { Image(systemName: icon).foregroundStyle(color) }
                .font(.subheadline).foregroundStyle(.secondary)
            Text("\(value)").font(.system(size: 26, weight: .semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }
}

struct ServerCard: View {
    let alias: String
    let host: HostEntry?
    let state: MonitorModel.State

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                badge
                Text(alias).font(.headline).lineLimit(1)
                Spacer()
                if case .ok(let s) = state { Text("\(s.latencyMs) ms").font(.caption).monospacedDigit().foregroundStyle(.secondary).help("Waktu bolak-balik perintah lewat SSH") }
                OpenButtons(alias: alias)
            }
            Text([host?.user, host?.hostName].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "@"))
                .font(.caption).foregroundStyle(.secondary)
            switch state {
            case .ok(let s): details(s)
            case .loading: ProgressView().controlSize(.small)
            case .needsLogin:
                Text("Kunci butuh passphrase. Buka terminal (ikon ▸_) dan login sekali; monitor ikut memakai koneksi itu, atau simpan passphrase di Keychain.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .offline(let m), .unsupported(let m):
                Text(m).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }

    @ViewBuilder var badge: some View {
        switch state {
        case .ok: Label("Online", systemImage: "checkmark.circle.fill").labelStyle(StatusLabel(color: StatusColor.good))
        case .offline: Label("Offline", systemImage: "xmark.circle.fill").labelStyle(StatusLabel(color: StatusColor.critical))
        case .needsLogin: Label("Perlu login", systemImage: "lock.fill").labelStyle(StatusLabel(color: StatusColor.warning))
        case .unsupported: Label("Bukan Linux", systemImage: "questionmark.circle.fill").labelStyle(StatusLabel(color: .secondary))
        case .loading: EmptyView()
        }
    }

    func details(_ s: ServerStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Label("\(s.cores) core", systemImage: "cpu")
                Label(bytes(s.memTotalKB * 1024), systemImage: "memorychip")
                Label(bytes(s.diskTotalKB * 1024), systemImage: "internaldrive")
                Label(uptime(s.uptime), systemImage: "clock")
            }
            .font(.caption).foregroundStyle(.secondary)
            Meter(label: "CPU", value: s.cpu)
            Meter(label: "RAM", value: s.memUsed)
            Meter(label: "Disk", value: s.diskUsed)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                GridRow {
                    Text("Network").foregroundStyle(.secondary)
                    Label(rate(s.netTx), systemImage: "arrow.up").help("Kirim")
                    Label(rate(s.netRx), systemImage: "arrow.down").help("Terima")
                }
                GridRow {
                    Text("Disk I/O").foregroundStyle(.secondary)
                    Label(rate(s.diskRead), systemImage: "arrow.down.doc").help("Baca")
                    Label(rate(s.diskWrite), systemImage: "arrow.up.doc").help("Tulis")
                }
            }
            .font(.caption).monospacedDigit()
        }
    }

    func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .memory) }
    func rate(_ b: Double) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file) + "/s" }
    func uptime(_ t: TimeInterval) -> String {
        let d = Int(t) / 86400, h = Int(t) % 86400 / 3600, m = Int(t) % 3600 / 60
        return d > 0 ? "\(d) hari \(h) jam" : "\(h) jam \(m) mnt"
    }
}

struct StatusLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(color)
            configuration.title.font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Thin horizontal meter: accent fill; warning/critical colors only above thresholds, with an icon.
struct Meter: View {
    let label: String
    let value: Double

    var level: (Color, String?) {
        value >= 0.9 ? (StatusColor.critical, "exclamationmark.octagon.fill")
            : value >= 0.75 ? (StatusColor.warning, "exclamationmark.triangle.fill")
            : (Color.accentColor, nil)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(level.0).frame(width: max(6, g.size.width * min(1, value)))
                }
            }
            .frame(height: 8)
            Text("\(Int((value * 100).rounded()))%").font(.caption).monospacedDigit().frame(width: 38, alignment: .trailing)
            Image(systemName: level.1 ?? "circle").foregroundStyle(level.0).opacity(level.1 == nil ? 0 : 1).frame(width: 14)
                .accessibilityHidden(level.1 == nil)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(Int((value * 100).rounded())) persen")
    }
}
