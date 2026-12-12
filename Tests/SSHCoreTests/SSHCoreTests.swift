import XCTest
@testable import SSHCore

final class SSHConfigTests: XCTestCase {
    let sample = """
    # global settings
    AddKeysToAgent yes

    # kantor
    Host web-prod
      HostName 203.0.113.10
      User deploy
      IdentityFile ~/.ssh/web_ed25519
      # catatan di dalam blok

    Host lab
    \tHostName=192.168.0.10
    \tPort 1745

    Host *
      ServerAliveInterval 30

    """

    func testParse() {
        let c = SSHConfig(text: sample)
        XCTAssertEqual(c.hosts.map(\.alias), ["web-prod", "lab", "*"])
        XCTAssertEqual(c.hosts[0], HostEntry(alias: "web-prod", hostName: "203.0.113.10", user: "deploy", identityFile: "~/.ssh/web_ed25519"))
        XCTAssertEqual(c.hosts[1], HostEntry(alias: "lab", hostName: "192.168.0.10", port: "1745"))
    }

    func testRoundTripUnchanged() {
        XCTAssertEqual(SSHConfig(text: sample).text, sample)
        var c = SSHConfig(text: sample)
        c.upsert(c.hosts[1], replacing: "lab") // no-op edit must not touch anything
        XCTAssertEqual(c.text, sample)
    }

    func testEditOnlyTouchesChangedLines() {
        var c = SSHConfig(text: sample)
        var e = c.hosts[1]
        e.user = "root"; e.port = "2222"
        c.upsert(e, replacing: "lab")
        let expected = sample
            .replacingOccurrences(of: "\tPort 1745", with: "\tPort 2222\n\tUser root")
        XCTAssertEqual(c.text, expected)
        XCTAssertEqual(c.hosts[1], HostEntry(alias: "lab", hostName: "192.168.0.10", user: "root", port: "2222"))
    }

    func testRenameAndClearField() {
        var c = SSHConfig(text: sample)
        var e = c.hosts[0]
        e.alias = "pay"; e.identityFile = ""
        c.upsert(e, replacing: "web-prod")
        let expected = sample
            .replacingOccurrences(of: "Host web-prod", with: "Host pay")
            .replacingOccurrences(of: "  IdentityFile ~/.ssh/web_ed25519\n", with: "")
        XCTAssertEqual(c.text, expected)
    }

    func testAddGoesBeforeCatchAll() {
        var c = SSHConfig(text: sample)
        c.upsert(HostEntry(alias: "homelab", hostName: "100.64.0.5", user: "sat", port: "1745", identityFile: "~/.ssh/my key"))
        XCTAssertEqual(c.hosts.map(\.alias), ["web-prod", "lab", "homelab", "*"])
        XCTAssertEqual(c.hosts[2].identityFile, "~/.ssh/my key")
        XCTAssertTrue(c.text.contains("IdentityFile \"~/.ssh/my key\""))
        XCTAssertTrue(c.text.hasPrefix(sample.components(separatedBy: "Host *")[0]))
    }

    func testAddToEmptyAndAppend() {
        var c = SSHConfig(text: "")
        c.upsert(HostEntry(alias: "a", hostName: "1.2.3.4"))
        XCTAssertEqual(c.text, "Host a\n    HostName 1.2.3.4\n")
        c.upsert(HostEntry(alias: "b", user: "x"))
        XCTAssertEqual(c.text, "Host a\n    HostName 1.2.3.4\n\nHost b\n    User x\n")
    }

    func testRemoveKeepsOtherLines() {
        var c = SSHConfig(text: sample)
        c.remove(alias: "lab")
        XCTAssertEqual(c.hosts.map(\.alias), ["web-prod", "*"])
        XCTAssertEqual(c.text, sample.replacingOccurrences(of: "Host lab\n\tHostName=192.168.0.10\n\tPort 1745\n\n", with: ""))
        c.remove(alias: "web-prod")
        XCTAssertTrue(c.text.contains("# kantor\n"), "comments outside the block stay")
        XCTAssertTrue(c.text.contains("# catatan di dalam blok"), "trailing comment lines stay")
    }

    func testValidation() {
        XCTAssertNil(HostEntry(alias: "ok", port: "22").validationError())
        XCTAssertNotNil(HostEntry(alias: "a b").validationError())
        XCTAssertNotNil(HostEntry(alias: "x", port: "99999").validationError())
        XCTAssertNotNil(HostEntry(alias: "x", hostName: "h\nHost evil").validationError())
    }

    func testSaveMakesBackupAndMode600() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(try ConfigFile.save(SSHConfig(text: sample), dir: dir))
        var c = ConfigFile.load(dir: dir)
        c.remove(alias: "lab")
        let bak = try XCTUnwrap(ConfigFile.save(c, dir: dir))
        XCTAssertEqual(try String(contentsOf: bak, encoding: .utf8), sample)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("config").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }
}

final class KnownHostsTests: XCTestCase {
    func testParseAndUnaliased() {
        let text = """
        [203.0.113.10]:1745 ssh-ed25519 AAAA
        [203.0.113.10]:1745 ssh-rsa AAAA
        192.168.0.5,fe80::1 ecdsa-sha2-nistp256 AAAA
        homelab ssh-ed25519 AAAA
        |1|hash= ssh-ed25519 AAAA
        @cert-authority *.x ssh-rsa AAAA
        """
        let k = KnownHosts.parse(text)
        XCTAssertEqual(k, [KnownHost(host: "203.0.113.10", port: "1745"), KnownHost(host: "192.168.0.5", port: "22"), KnownHost(host: "homelab", port: "22")])
        let cfg = [HostEntry(alias: "srv", hostName: "203.0.113.10", port: "1745"), HostEntry(alias: "homelab")]
        XCTAssertEqual(KnownHosts.unaliased(k, config: cfg), [KnownHost(host: "192.168.0.5", port: "22")])
    }
}

final class KeyAndScriptTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testGenerateImportComment() throws {
        let s = KeyStore(dir: dir)
        try s.generate(name: "test_ed", comment: "uji coba", passphrase: "")
        XCTAssertThrowsError(try s.generate(name: "test_ed", comment: "", passphrase: ""))
        XCTAssertThrowsError(try s.generate(name: "../evil", comment: "", passphrase: ""))
        var k = try XCTUnwrap(s.list().first)
        XCTAssertEqual(k.type, "ED25519"); XCTAssertEqual(k.comment, "uji coba"); XCTAssertNotNil(k.privURL)
        XCTAssertTrue(k.fingerprint.hasPrefix("SHA256:"))

        try s.setComment(k, "alias baru")
        k = try XCTUnwrap(s.list().first)
        XCTAssertEqual(k.comment, "alias baru")

        XCTAssertThrowsError(try s.importPublic(name: "bad", text: "bukan key"))
        XCTAssertThrowsError(try s.importPublic(name: "priv", text: "-----BEGIN OPENSSH PRIVATE KEY-----"))
        try s.importPublic(name: "teman", text: k.publicLine.replacingOccurrences(of: "alias baru", with: "teman@laptop") + "\n")
        let t = try XCTUnwrap(s.list().first { $0.name == "teman" })
        XCTAssertNil(t.privURL); XCTAssertEqual(t.comment, "teman@laptop")
    }

    func testTrashMovesBothFiles() throws {
        let s = KeyStore(dir: dir)
        try s.generate(name: "buang", comment: "shelldock-test", passphrase: "")
        let moved = try s.trash(try XCTUnwrap(s.list().first))
        XCTAssertEqual(moved.count, 2)
        XCTAssertTrue(s.list().isEmpty)
        moved.forEach { try? FileManager.default.removeItem(at: $0) } // clean our own test files out of the Trash
    }

    func sh(_ script: String, home: URL) throws -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", script]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let o = Pipe(); p.standardOutput = o; p.standardError = o
        try p.run(); p.waitUntilExit()
        let out = String(data: o.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(p.terminationStatus, 0, out)
        return out
    }

    func testScriptsAddOnceAndRemove() throws {
        let key = SSHKey(name: "k", pubURL: dir, publicLine: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBLOB it's mine")
        let other = "ssh-rsa AAAAB3OTHER other@host"
        let ssh = dir.appendingPathComponent(".ssh")
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
        try other.write(to: ssh.appendingPathComponent("authorized_keys"), atomically: true, encoding: .utf8) // no trailing newline

        XCTAssertTrue(try sh(ServerScript.add(key, user: ""), home: dir).contains("ditambahkan"))
        XCTAssertTrue(try sh(ServerScript.add(key, user: ""), home: dir).contains("sudah ada"))
        let ak = ssh.appendingPathComponent("authorized_keys")
        XCTAssertEqual(try String(contentsOf: ak, encoding: .utf8), other + "\n" + key.publicLine + "\n")
        let fm = FileManager.default
        XCTAssertEqual(try fm.attributesOfItem(atPath: ssh.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try fm.attributesOfItem(atPath: ak.path)[.posixPermissions] as? Int, 0o600)

        XCTAssertTrue(try sh(ServerScript.remove(key, user: ""), home: dir).contains("dicabut"))
        XCTAssertEqual(try String(contentsOf: ak, encoding: .utf8), other + "\n")
        XCTAssertEqual(try fm.attributesOfItem(atPath: ak.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertTrue(try sh(ServerScript.remove(key, user: ""), home: dir).contains("tidak ditemukan"))
    }

    func testUserValidation() {
        XCTAssertTrue(ServerScript.validUser("deploy"))
        XCTAssertTrue(ServerScript.validUser(""))
        XCTAssertFalse(ServerScript.validUser("x; rm -rf /"))
        XCTAssertFalse(ServerScript.validUser("$(id)"))
    }
}

/// Run with SHELLDOCK_SSH_DIR=<copy of ~/.ssh> to check a real config survives parse/edit/remove.
final class RealCopyTests: XCTestCase {
    func testRealConfigCopy() throws {
        guard let d = ProcessInfo.processInfo.environment["SHELLDOCK_SSH_DIR"] else { throw XCTSkip("SHELLDOCK_SSH_DIR not set") }
        let dir = URL(fileURLWithPath: d)
        let original = ConfigFile.load(dir: dir)
        XCTAssertEqual(SSHConfig(text: original.text), original)
        var c = original
        for h in c.hosts { c.upsert(h, replacing: h.alias) }
        XCTAssertEqual(c.text, original.text, "no-op edits change nothing")
        c.upsert(HostEntry(alias: "zz-test", hostName: "192.0.2.1", user: "u"))
        c.remove(alias: "zz-test")
        XCTAssertEqual(c.hosts, original.hosts)
        print("hosts:", original.hosts.map(\.alias), "known w/o alias:", KnownHosts.unaliased(KnownHosts.load(dir: dir), config: original.hosts).count,
              "keys:", KeyStore(dir: dir).list().map { "\($0.name) \($0.type) \($0.comment)" })
    }
}

final class KeyEditTests: XCTestCase {
    func testPassphraseRenameAndConfig() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = KeyStore(dir: dir)
        try s.generate(name: "a", comment: "c", passphrase: "rahasia1")
        var k = try XCTUnwrap(s.list().first)
        XCTAssertEqual(k.encrypted, true)
        XCTAssertThrowsError(try s.changePassphrase(k, old: "salah", new: ""))
        try s.changePassphrase(k, old: "rahasia1", new: "")
        k = try XCTUnwrap(s.list().first)
        XCTAssertEqual(k.encrypted, false)
        try s.changePassphrase(k, old: "", new: "baru123")
        XCTAssertEqual(s.list().first?.encrypted, true)

        try s.rename(k, to: "b")
        XCTAssertEqual(s.list().map(\.name), ["b"])
        XCTAssertNotNil(s.list().first?.privURL)
        XCTAssertThrowsError(try s.rename(try XCTUnwrap(s.list().first), to: "b"))

        var c = SSHConfig(text: "Host x\n  IdentityFile ~/.ssh/a\nHost y\n  IdentityFile a\nHost z\n  IdentityFile ~/.ssh/ab\n")
        c.renameIdentityFile("a", to: "b")
        XCTAssertEqual(c.text, "Host x\n  IdentityFile ~/.ssh/b\nHost y\n  IdentityFile b\nHost z\n  IdentityFile ~/.ssh/ab\n")
    }
}

final class SFTPParseTests: XCTestCase {
    func testParseListAndPwd() {
        let out = """
        sftp> cd "/home/deploy"
        sftp> pwd
        Remote working directory: /home/deploy
        sftp> ls -la
        drwxr-x---    5 deploy    deploy        4096 Dec 12 10:02 .
        drwxr-xr-x    4 root     root         4096 Jan  3  2025 ..
        -rw-r--r--    1 deploy    deploy         220 Jan  3  2025 .bashrc
        drwxrwxr-x    2 deploy    deploy        4096 Dec 12 10:02 my app
        lrwxrwxrwx    1 deploy    deploy          11 Dec  1 09:00 web
        -rw-r--r--    1 deploy    deploy     1048576 Nov 30 23:59 "quoted" file.txt
        -rw-r--r--    ? alice    staff           3 Dec 12 12:55 zz no-links.txt
        """
        XCTAssertEqual(SFTP.parsePwd(out), "/home/deploy")
        let f = SFTP.parseList(out)
        XCTAssertEqual(f.map(\.name), ["..", "my app", ".bashrc", "\"quoted\" file.txt", "web", "zz no-links.txt"])
        XCTAssertTrue(f[1].isDir); XCTAssertTrue(f[4].isLink)
        XCTAssertEqual(f[3].size, 1048576); XCTAssertEqual(f[3].modified, "Nov 30 23:59")
        XCTAssertEqual(f[0].modified, "Jan  3  2025")
    }

    func testQuoteAndJoin() {
        XCTAssertEqual(SFTP.q(#"a "b"\c"#), #""a \"b\"\\c""#)
        XCTAssertEqual(SFTP.join("/home/x", "y"), "/home/x/y")
        XCTAssertEqual(SFTP.join("/", "etc"), "/etc")
        XCTAssertEqual(SFTP.join("/home/x", ".."), "/home")
        XCTAssertEqual(SFTP.join("/home", ".."), "/")
        XCTAssertEqual(SFTP.join("/", ".."), "/")
    }
}

final class MonitorTests: XCTestCase {
    /// Runs the real probe script against a fake /proc whose counters change between the two reads.
    func testScriptOnFakeProc() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let proc = root.appendingPathComponent("proc")
        try FileManager.default.createDirectory(at: proc.appendingPathComponent("net"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func w(_ name: String, _ text: String) throws { try text.write(to: proc.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        func snapshot(_ k: Int) throws {
            try w("stat", "cpu  \(100 + 30 * k) 0 \(50 + 10 * k) \(800 + 60 * k) \(10) 0 \(5) 0 0 0\ncpu0 1 2 3 4 5 6 7 8\n")
            try w("net/dev", "Inter-|   Receive\n face |bytes\n    lo: 999 1 0 0 0 0 0 0 999 1 0 0 0 0 0 0\n  eth0:\(1000 + 2048 * k) 10 0 0 0 0 0 0 \(500 + 1024 * k) 5 0 0 0 0 0 0\n")
            try w("diskstats", "   8       0 sda 100 0 \(1000 + 8 * k) 0 50 0 \(2000 + 4 * k) 0 0 0 0\n   8       1 sda1 100 0 99999 0 50 0 99999 0 0 0 0\n   7       0 loop0 1 0 99999 0 0 0 99999 0 0 0 0\n")
        }
        try snapshot(0)
        try w("meminfo", "MemTotal:        2000000 kB\nMemFree:          100000 kB\nMemAvailable:     500000 kB\n")
        try w("cpuinfo", "processor\t: 0\nmodel\t: x\n\nprocessor\t: 1\n")
        try w("uptime", "3974400.55 100.0\n")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-s"]
        p.environment = ["R": root.path, "PATH": "/usr/bin:/bin"]
        let inp = Pipe(), out = Pipe()
        p.standardInput = inp; p.standardOutput = out
        try p.run()
        inp.fileHandleForWriting.write(Monitor.script.data(using: .utf8)!); try inp.fileHandleForWriting.close()
        Thread.sleep(forTimeInterval: 0.4)
        try snapshot(1) // lands during the script's `sleep 1`
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let s = try XCTUnwrap(Monitor.parse(text), text)
        XCTAssertEqual(s.cpu, 40.0 / 100.0, accuracy: 0.001)   // busy 40 of 100 jiffies
        XCTAssertEqual(s.netRx, 2048); XCTAssertEqual(s.netTx, 1024)
        XCTAssertEqual(s.diskRead, 8 * 512); XCTAssertEqual(s.diskWrite, 4 * 512)
        XCTAssertEqual(s.memUsed, 0.75, accuracy: 0.001); XCTAssertEqual(s.memTotalKB, 2000000)
        XCTAssertEqual(s.cores, 2); XCTAssertEqual(s.uptime, 3974400.55)
        XCTAssertGreaterThan(s.diskTotalKB, 0)
    }

    func testUnsupportedAndGarbage() {
        XCTAssertNil(Monitor.parse("UNSUPPORTED Darwin"))
        XCTAssertNil(Monitor.parse(""))
    }
}
