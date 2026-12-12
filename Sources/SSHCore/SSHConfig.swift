import Foundation

public struct HostEntry: Equatable, Identifiable {
    public var alias: String
    public var hostName = ""
    public var user = ""
    public var port = ""
    public var identityFile = ""
    public var id: String { alias }

    public init(alias: String, hostName: String = "", user: String = "", port: String = "", identityFile: String = "") {
        self.alias = alias; self.hostName = hostName; self.user = user; self.port = port; self.identityFile = identityFile
    }

    /// nil = valid, otherwise an Indonesian error message.
    public func validationError() -> String? {
        let all = [alias, hostName, user, port, identityFile]
        if all.contains(where: { $0.contains("\n") || $0.contains("\r") || $0.contains("\"") }) { return "Isian tidak boleh berisi baris baru atau tanda kutip." }
        if alias.isEmpty || alias.contains(where: \.isWhitespace) { return "Alias wajib diisi dan tanpa spasi." }
        if alias.contains("*") || alias.contains("?") || alias.hasPrefix("!") { return "Alias tidak boleh berupa pola (*, ?, !)." }
        if hostName.contains(where: \.isWhitespace) || user.contains(where: \.isWhitespace) { return "HostName/User tidak boleh berisi spasi." }
        if !port.isEmpty, !(Int(port).map { (1...65535).contains($0) } ?? false) { return "Port harus angka 1–65535." }
        return nil
    }
}

/// Line-preserving ~/.ssh/config model: only lines that are actually changed get rewritten.
public struct SSHConfig: Equatable {
    public private(set) var lines: [String]

    public init(text: String) { lines = text.components(separatedBy: "\n") }
    public var text: String { lines.joined(separator: "\n") }

    static let fields: [(key: String, name: String, path: WritableKeyPath<HostEntry, String>)] = [
        ("hostname", "HostName", \.hostName), ("user", "User", \.user),
        ("port", "Port", \.port), ("identityfile", "IdentityFile", \.identityFile),
    ]

    /// Splits a directive into lowercased keyword and (unquoted) value; nil for blank/comment lines.
    static func split(_ line: String) -> (key: String, value: String)? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.hasPrefix("#") { return nil }
        guard let i = t.firstIndex(where: { $0.isWhitespace || $0 == "=" }) else { return (t.lowercased(), "") }
        var rest = t[i...].drop(while: \.isWhitespace)
        if rest.first == "=" { rest = rest.dropFirst().drop(while: \.isWhitespace) }
        var v = String(rest)
        if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") { v = String(v.dropFirst().dropLast()) }
        return (String(t[..<i]).lowercased(), v)
    }

    static func indent(_ line: String) -> String { String(line.prefix(while: { $0 == " " || $0 == "\t" })) }
    static func quoted(_ v: String) -> String { v.contains(" ") ? "\"\(v)\"" : v }

    struct Block { var start: Int; var end: Int; var entry: HostEntry }

    /// Host blocks: from a `Host` line up to (not including) the next `Host`/`Match` line.
    func blocks() -> [Block] {
        var out: [Block] = []
        var open = false
        for (i, line) in lines.enumerated() {
            guard let d = Self.split(line) else { continue }
            if d.key == "host" || d.key == "match" {
                if open { out[out.count - 1].end = i }
                open = d.key == "host"
                if open { out.append(Block(start: i, end: lines.count, entry: HostEntry(alias: d.value))) }
            } else if open, let f = Self.fields.first(where: { $0.key == d.key }), out[out.count - 1].entry[keyPath: f.path].isEmpty {
                out[out.count - 1].entry[keyPath: f.path] = d.value // ssh semantics: first value wins
            }
        }
        return out
    }

    public var hosts: [HostEntry] { blocks().map(\.entry) }

    /// Last directive line of a block (so trailing comments/blank lines stay untouched).
    func lastDirective(_ b: Block) -> Int { (b.start..<b.end).last(where: { Self.split(lines[$0]) != nil }) ?? b.start }

    /// Adds `e`, or updates the block whose alias is `original`.
    public mutating func upsert(_ e: HostEntry, replacing original: String? = nil) {
        guard let original, let b = blocks().first(where: { $0.entry.alias == original }) else { return insertNew(e) }
        var end = b.end
        if b.entry.alias != e.alias { lines[b.start] = Self.indent(lines[b.start]) + "Host " + e.alias }
        for f in Self.fields {
            let value = e[keyPath: f.path]
            if b.entry[keyPath: f.path] == value { continue }
            if let i = (b.start + 1..<end).first(where: { Self.split(lines[$0])?.key == f.key }) {
                if value.isEmpty { lines.remove(at: i); end -= 1 }
                else { lines[i] = Self.indent(lines[i]) + f.name + " " + Self.quoted(value) }
            } else if !value.isEmpty {
                let last = lastDirective(Block(start: b.start, end: end, entry: e))
                let ind = last == b.start ? Self.indent(lines[b.start]) + "    " : Self.indent(lines[last])
                lines.insert(ind + f.name + " " + Self.quoted(value), at: last + 1); end += 1
            }
        }
    }

    mutating func insertNew(_ e: HostEntry) {
        var block = ["Host " + e.alias]
        for f in Self.fields where !e[keyPath: f.path].isEmpty { block.append("    " + f.name + " " + Self.quoted(e[keyPath: f.path])) }
        // Put it before a catch-all `Host *`, otherwise that block's values would win (first value wins).
        if let star = blocks().first(where: { $0.entry.alias == "*" }) {
            lines.insert(contentsOf: block + [""], at: star.start)
            return
        }
        while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        if !lines.isEmpty { lines.append("") }
        lines += block + [""]
    }

    /// Points every IdentityFile that names key file `old` at `new`, keeping its directory part.
    public mutating func renameIdentityFile(_ old: String, to new: String) {
        for h in hosts where (h.identityFile as NSString).lastPathComponent == old {
            var e = h
            let dir = (h.identityFile as NSString).deletingLastPathComponent
            e.identityFile = dir.isEmpty ? new : dir + "/" + new
            upsert(e, replacing: h.alias)
        }
    }

    public mutating func remove(alias: String) {
        guard let b = blocks().first(where: { $0.entry.alias == alias }) else { return }
        let last = lastDirective(b)
        lines.removeSubrange(b.start...last)
        if b.start < lines.count, lines[b.start].trimmingCharacters(in: .whitespaces).isEmpty,
           b.start == 0 || lines[b.start - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            lines.remove(at: b.start)
        }
        if lines.isEmpty { lines = [""] }
    }
}

public enum ConfigFile {
    public static func load(dir: URL) -> SSHConfig {
        SSHConfig(text: (try? String(contentsOf: dir.appendingPathComponent("config"), encoding: .utf8)) ?? "")
    }

    /// Backs up the current config (config.bak-YYYYMMDD-HHMMSS), then writes with mode 600. Returns the backup URL.
    @discardableResult
    public static func save(_ c: SSHConfig, dir: URL) throws -> URL? {
        let url = dir.appendingPathComponent("config").resolvingSymlinksInPath()
        let fm = FileManager.default
        var backup: URL?
        if fm.fileExists(atPath: url.path) {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            var b = url.deletingLastPathComponent().appendingPathComponent("config.bak-" + f.string(from: Date()))
            var n = 1
            while fm.fileExists(atPath: b.path) { n += 1; b = url.deletingLastPathComponent().appendingPathComponent("config.bak-\(f.string(from: Date()))-\(n)") }
            try fm.copyItem(at: url, to: b)
            backup = b
        }
        try c.text.write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return backup
    }
}
