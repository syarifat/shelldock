import Foundation

public struct ServerStats: Equatable {
    public var cpu: Double = 0            // 0...1
    public var memUsed: Double = 0        // 0...1
    public var memTotalKB: Int64 = 0
    public var diskUsed: Double = 0       // 0...1 of "/"
    public var diskTotalKB: Int64 = 0
    public var cores = 0
    public var uptime: TimeInterval = 0
    public var netRx: Double = 0          // bytes/s
    public var netTx: Double = 0
    public var diskRead: Double = 0       // bytes/s
    public var diskWrite: Double = 0
    public var latencyMs: Int = 0
}

/// Read-only Linux probe: reads /proc twice, 1 s apart, so rates can be computed. Runs as `sh -s` over ssh.
public enum Monitor {
    /// `R` prefixes /proc so tests can point it at a fake tree.
    public static let script = #"""
    P="${R:-}/proc"
    cpu() { awk '/^cpu /{print $2+$3+$4+$5+$6+$7+$8+$9, $5+$6}' "$P/stat"; }
    net() { awk 'NR>2{sub(/:/," "); if($1!="lo"){rx+=$2; tx+=$10}} END{print rx+0, tx+0}' "$P/net/dev"; }
    dsk() { awk '$3~/^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme[0-9]+n[0-9]+|mmcblk[0-9]+)$/{r+=$6; w+=$10} END{print r*512, w*512}' "$P/diskstats"; }
    [ -r "$P/stat" ] || { echo "UNSUPPORTED $(uname -s)"; exit 0; }
    c1=$(cpu); n1=$(net); d1=$(dsk)
    sleep 1
    c2=$(cpu); n2=$(net); d2=$(dsk)
    echo "CPU $c1 $c2"
    echo "NET $n1 $n2"
    echo "DISK $d1 $d2"
    echo "MEM $(awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{print t+0, a+0}' "$P/meminfo")"
    echo "CORES $(grep -c '^processor' "$P/cpuinfo")"
    echo "UP $(cut -d' ' -f1 "$P/uptime")"
    echo "DF $(df -kP / | awk 'NR==2{print $2, $3}')"
    """#

    /// nil when the host is not Linux (no /proc) or the output is unusable.
    public static func parse(_ out: String, interval: Double = 1) -> ServerStats? {
        var f: [String: [Double]] = [:]
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard let key = parts.first else { continue }
            f[String(key)] = parts.dropFirst().compactMap { Double($0) }
        }
        guard let c = f["CPU"], c.count == 4 else { return nil }
        var s = ServerStats()
        let total = c[2] - c[0], idle = c[3] - c[1]
        s.cpu = total > 0 ? min(1, max(0, 1 - idle / total)) : 0
        if let n = f["NET"], n.count == 4 { s.netRx = max(0, n[2] - n[0]) / interval; s.netTx = max(0, n[3] - n[1]) / interval }
        if let d = f["DISK"], d.count == 4 { s.diskRead = max(0, d[2] - d[0]) / interval; s.diskWrite = max(0, d[3] - d[1]) / interval }
        if let m = f["MEM"], m.count == 2, m[0] > 0 { s.memTotalKB = Int64(m[0]); s.memUsed = 1 - m[1] / m[0] }
        if let k = f["CORES"]?.first { s.cores = Int(k) }
        if let u = f["UP"]?.first { s.uptime = u }
        if let d = f["DF"], d.count == 2, d[0] > 0 { s.diskTotalKB = Int64(d[0]); s.diskUsed = d[1] / d[0] }
        return s
    }
}

extension RemoteSession {
    /// Non-interactive: shares the window's connection if one is open, else makes its own quiet master (key without passphrase / agent).
    var probeArgs: [String] { common + ["-o", "BatchMode=yes", "-o", "ConnectTimeout=6", "-o", "ControlMaster=auto", "-o", "ControlPersist=120", alias] }

    public func stats() async throws -> ServerStats {
        let out = try await Self.run("/usr/bin/ssh", probeArgs + ["sh -s"], stdin: Monitor.script)
        if out.hasPrefix("UNSUPPORTED") { throw SSHError("Monitoring hanya untuk server Linux (\(out.dropFirst(12).trimmingCharacters(in: .whitespacesAndNewlines))).") }
        guard var s = Monitor.parse(out) else { throw SSHError("Output monitoring tidak dikenali.") }
        // shortcut: "ping" = round trip of a no-op command over the already-open connection, not ICMP.
        let t0 = Date()
        _ = try? await Self.run("/usr/bin/ssh", probeArgs + ["true"], stdin: "")
        s.latencyMs = Int(Date().timeIntervalSince(t0) * 1000)
        return s
    }
}
