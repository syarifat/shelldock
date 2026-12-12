import Foundation

public struct RemoteFile: Identifiable, Equatable {
    public var name: String
    public var isDir: Bool
    public var isLink: Bool
    public var size: Int64
    public var perms: String
    public var modified: String
    public var id: String { name }
}

/// One host: the terminal's ssh becomes the ControlMaster, sftp reuses that connection (no second login).
public struct RemoteSession: Sendable {
    public let alias: String
    public let configFile: URL?   // set when running on a copy of ~/.ssh

    public init(alias: String, sshDir: URL = SSHPaths.dir) {
        self.alias = alias
        let real = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        configFile = sshDir.standardizedFileURL == real.standardizedFileURL ? nil : sshDir.appendingPathComponent("config")
    }

    /// Unix sockets are limited to ~104 bytes, so keep the path short: /tmp/shelldock-<uid>/<hash>.
    static var controlDir: String {
        let d = "/tmp/shelldock-\(getuid())"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return d
    }

    var common: [String] {
        (configFile.map { ["-F", $0.path] } ?? []) + ["-o", "ControlPath=\(Self.controlDir)/%C"]
    }

    /// Args for /usr/bin/ssh in the terminal: logs in interactively and keeps the master 10 min after exit.
    public var terminalArgs: [String] { common + ["-o", "ControlMaster=auto", "-o", "ControlPersist=600", alias] }

    /// SFTP-only windows: log in (passphrase / host key prompts) without opening a shell.
    public var loginArgs: [String] { common + ["-N", "-o", "ControlMaster=auto", "-o", "ControlPersist=600", alias] }

    /// Runs an sftp batch. BatchMode: it never prompts — it rides the terminal's connection, or a key that needs no passphrase.
    public func sftp(_ commands: [String]) async throws -> String {
        try await Self.run("/usr/bin/sftp", common + ["-q", "-o", "ControlMaster=no", "-o", "BatchMode=yes", "-b", "-", alias],
                           stdin: commands.joined(separator: "\n") + "\n")
    }

    public func closeMaster() {
        _ = try? Self.runSync("/usr/bin/ssh", common + ["-O", "exit", alias])
    }

    static func runSync(_ exe: String, _ args: [String], stdin: String = "") throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = inp
        try p.run()
        inp.fileHandleForWriting.write(stdin.data(using: .utf8)!)
        try? inp.fileHandleForWriting.close()
        // Read stderr concurrently so a chatty stderr can't fill its pipe and deadlock.
        var errData = Data()
        let g = DispatchGroup(); g.enter()
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        g.wait(); p.waitUntilExit()
        let text = String(decoding: o, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            let e = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw SSHError(e.isEmpty ? "Perintah gagal (kode \(p.terminationStatus))." : e)
        }
        return text
    }

    static func run(_ exe: String, _ args: [String], stdin: String) async throws -> String {
        try await withCheckedThrowingContinuation { c in
            DispatchQueue.global().async { c.resume(with: Result { try runSync(exe, args, stdin: stdin) }) }
        }
    }
}

public enum SFTP {
    /// sftp batch argument quoting: double quotes, backslash-escaped.
    public static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public static func parsePwd(_ out: String) -> String? {
        out.split(separator: "\n").last { $0.hasPrefix("Remote working directory: ") }
            .map { String($0.dropFirst("Remote working directory: ".count)) }
    }

    static let lsLine = try! NSRegularExpression(pattern:
        #"^([-dlcbps])[-rwxsStT]{9}\S*\s+\S+\s+\S+\s+\S+\s+(\d+)\s+(\w{3}\s+\d{1,2}\s+[\d:]{4,5})\s(.+)$"#)

    /// Parses sftp's `ls -la` long listing; skips the echoed "sftp>" lines and ".".
    public static func parseList(_ out: String) -> [RemoteFile] {
        var files: [RemoteFile] = []
        for raw in out.split(separator: "\n") {
            let line = String(raw)
            let ns = line as NSString
            guard let m = lsLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let type = ns.substring(with: m.range(at: 1))
            var name = ns.substring(with: m.range(at: 4))
            if name.hasPrefix(" ") { name = String(name.drop(while: { $0 == " " })) }
            if name == "." { continue }
            files.append(RemoteFile(name: name, isDir: type == "d", isLink: type == "l",
                                    size: Int64(ns.substring(with: m.range(at: 2))) ?? 0,
                                    perms: String(line.prefix(10)), modified: ns.substring(with: m.range(at: 3))))
        }
        return files.sorted { ($0.name == "..") != ($1.name == "..") ? $0.name == ".." : $0.isDir != $1.isDir ? $0.isDir : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Joins a remote directory and a name ("/" aware).
    public static func join(_ dir: String, _ name: String) -> String {
        if name == ".." { return dir == "/" ? "/" : ((dir as NSString).deletingLastPathComponent.isEmpty ? "/" : (dir as NSString).deletingLastPathComponent) }
        return dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }
}
