import Foundation

public enum SSHPaths {
    /// SHELLDOCK_SSH_DIR lets the app run against a copy of ~/.ssh (testing).
    public static var dir: URL {
        if let d = ProcessInfo.processInfo.environment["SHELLDOCK_SSH_DIR"], !d.isEmpty { return URL(fileURLWithPath: d) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
    }
}

public struct SSHError: LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

public struct SSHKey: Identifiable, Equatable {
    public var name: String          // file name without .pub
    public var pubURL: URL
    public var privURL: URL?         // only existence is checked; contents are never read
    public var type = ""
    public var bits = ""
    public var fingerprint = ""
    public var comment = ""
    public var publicLine = ""       // "type base64 comment"
    public var encrypted: Bool?      // private key protected by a passphrase; nil = no private key
    public var id: String { name }
    public var blob: String { publicLine.split(separator: " ").dropFirst().first.map(String.init) ?? "" }
}

/// Runs ssh-keygen without a TTY (stdin = /dev/null) so it can never hang on a prompt.
@discardableResult
func sshKeygen(_ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else {
        throw SSHError("ssh-keygen gagal: " + (String(data: e, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return String(data: o, encoding: .utf8) ?? ""
}

public struct KeyStore {
    public let dir: URL
    public init(dir: URL) { self.dir = dir }

    static let reserved: Set<String> = ["config", "known_hosts", "known_hosts.old", "authorized_keys", "environment", "rc"]

    public func list() -> [SSHKey] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".pub") }.sorted().compactMap { file in
            let pub = dir.appendingPathComponent(file)
            guard let line = try? String(contentsOf: pub, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                  !line.contains("PRIVATE KEY") else { return nil }
            let name = String(file.dropLast(4))
            let priv = dir.appendingPathComponent(name)
            var k = SSHKey(name: name, pubURL: pub, privURL: FileManager.default.fileExists(atPath: priv.path) ? priv : nil, publicLine: line)
            k.comment = line.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? ""
            // -P "" only succeeds on a key without passphrase; output (the public key) is discarded.
            if let p = k.privURL {
                do { try sshKeygen(["-y", "-P", "", "-f", p.path]); k.encrypted = false }
                catch { k.encrypted = error.localizedDescription.contains("passphrase") ? true : nil } // nil = unreadable/unknown
            }
            // "256 SHA256:xxx comment (ED25519)"
            if let fp = try? sshKeygen(["-l", "-f", pub.path]).trimmingCharacters(in: .whitespacesAndNewlines) {
                let parts = fp.split(separator: " ")
                k.bits = parts.first.map(String.init) ?? ""
                k.fingerprint = parts.dropFirst().first.map(String.init) ?? ""
                k.type = parts.last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "()")) } ?? ""
            }
            return k
        }
    }

    func checkNewName(_ name: String) throws {
        guard name.range(of: #"^[A-Za-z0-9_][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil, !name.hasSuffix(".pub"),
              !Self.reserved.contains(name) else { throw SSHError("Nama file hanya boleh huruf, angka, titik, minus, garis bawah.") }
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent(name).path) || fm.fileExists(atPath: dir.appendingPathComponent(name + ".pub").path) {
            throw SSHError("File \(name) atau \(name).pub sudah ada.")
        }
    }

    static func checkComment(_ c: String) throws {
        if c.contains("\n") || c.contains("\r") { throw SSHError("Komentar tidak boleh berisi baris baru.") }
    }

    /// shortcut: the passphrase goes through argv (-N), briefly visible to local `ps`; use ssh-keygen in Terminal if that matters.
    public func generate(name: String, comment: String, passphrase: String) throws {
        try checkNewName(name); try Self.checkComment(comment)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try sshKeygen(["-q", "-t", "ed25519", "-a", "100", "-f", dir.appendingPathComponent(name).path, "-C", comment, "-N", passphrase])
    }

    /// Validates a pasted public key with ssh-keygen before writing name.pub.
    public func importPublic(name: String, text: String) throws {
        try checkNewName(name)
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.contains("PRIVATE KEY") { throw SSHError("Itu private key. Yang ditempel harus public key (ssh-ed25519 / ssh-rsa ...).") }
        if line.isEmpty || line.contains("\n") { throw SSHError("Tempel tepat satu baris public key.") }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pub")
        try (line + "\n").write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        do { try sshKeygen(["-l", "-f", tmp.path]) } catch { throw SSHError("Bukan public key SSH yang valid.") }
        let dest = dir.appendingPathComponent(name + ".pub")
        try (line + "\n").write(to: dest, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dest.path)
    }

    /// Changes the comment in the .pub file only (the private key is not touched).
    public func setComment(_ key: SSHKey, _ comment: String) throws {
        try Self.checkComment(comment)
        let parts = key.publicLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { throw SSHError("Format public key tidak dikenali.") }
        let line = parts[0] + " " + parts[1] + (comment.isEmpty ? "" : " " + comment)
        try (line + "\n").write(to: key.pubURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: key.pubURL.path)
    }

    /// Re-encrypts the private key. Empty `new` removes the passphrase.
    /// shortcut: passphrases go through argv (-P/-N), briefly visible to local `ps`.
    public func changePassphrase(_ key: SSHKey, old: String, new: String) throws {
        guard let priv = key.privURL else { throw SSHError("Kunci ini tidak punya private key.") }
        do { try sshKeygen(["-q", "-p", "-P", old, "-N", new, "-f", priv.path]) }
        catch { throw SSHError("Gagal ganti passphrase — passphrase lama salah?") }
    }

    /// Renames name / name.pub. Config IdentityFile entries are updated by the caller.
    public func rename(_ key: SSHKey, to name: String) throws {
        try checkNewName(name)
        let fm = FileManager.default
        if let priv = key.privURL { try fm.moveItem(at: priv, to: dir.appendingPathComponent(name)) }
        do { try fm.moveItem(at: key.pubURL, to: dir.appendingPathComponent(name + ".pub")) }
        catch {
            if let priv = key.privURL { try? fm.moveItem(at: dir.appendingPathComponent(name), to: priv) } // undo half a rename
            throw error
        }
    }

    /// Moves the .pub and the private key to the Trash (never a permanent delete). Returns the URLs inside the Trash.
    @discardableResult
    public func trash(_ key: SSHKey) throws -> [URL] {
        var moved: [URL] = []
        for url in [key.pubURL, key.privURL].compactMap({ $0 }) {
            var res: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &res)
            if let r = res as URL? { moved.append(r) }
        }
        return moved
    }
}

public struct KnownHost: Hashable, Identifiable {
    public var host: String
    public var port: String
    public var id: String { "\(host):\(port)" }
}

public enum KnownHosts {
    /// First host name per line (`host`, `[host]:port`); hashed (|1|) and @marker lines are skipped.
    public static func parse(_ text: String) -> [KnownHost] {
        var seen = Set<KnownHost>(), out: [KnownHost] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("@"), !line.hasPrefix("|"),
                  let first = line.split(separator: " ").first?.split(separator: ",").first else { continue }
            var h = KnownHost(host: String(first), port: "22")
            if first.hasPrefix("["), let close = first.firstIndex(of: "]") {
                h.host = String(first[first.index(after: first.startIndex)..<close])
                h.port = String(first[close...].dropFirst(2))
                if h.port.isEmpty { h.port = "22" }
            }
            if seen.insert(h).inserted { out.append(h) }
        }
        return out
    }

    public static func load(dir: URL) -> [KnownHost] {
        parse((try? String(contentsOf: dir.appendingPathComponent("known_hosts"), encoding: .utf8)) ?? "")
    }

    /// Known hosts that no config entry points at (by HostName or alias, and port).
    public static func unaliased(_ known: [KnownHost], config: [HostEntry]) -> [KnownHost] {
        known.filter { k in
            !config.contains { e in
                let host = (e.hostName.isEmpty ? e.alias : e.hostName).lowercased()
                return (host == k.host.lowercased() || e.alias.lowercased() == k.host.lowercased()) && (e.port.isEmpty ? "22" : e.port) == k.port
            }
        }
    }
}
