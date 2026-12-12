import Foundation

/// Builds paste-ready POSIX sh scripts for a server. The app never runs them itself.
public enum ServerScript {
    /// Empty = the user running the script. Validated because the name is used in `eval echo ~user`.
    public static func validUser(_ u: String) -> Bool {
        u.isEmpty || u.range(of: #"^[A-Za-z_][A-Za-z0-9_.-]{0,31}$"#, options: .regularExpression) != nil
    }

    static func sq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func header(_ key: SSHKey, user: String, title: String) -> String {
        let home = user.isEmpty ? #"H="$HOME""# : #"H=$(eval echo "~$U")"#
        return """
        #!/bin/sh
        # \(title) — dibuat oleh ShellDock
        # Key: \(key.name) \(key.fingerprint) \(key.comment.replacingOccurrences(of: "\n", with: " "))
        set -eu
        U=\(sq(user))
        BLOB=\(sq(key.blob))
        \(home)
        [ -d "$H" ] || { echo "Home untuk user '$U' tidak ditemukan: $H" >&2; exit 1; }
        AK="$H/.ssh/authorized_keys"

        """
    }

    public static func add(_ key: SSHKey, user: String) -> String {
        header(key, user: user, title: "Tambah public key ke authorized_keys") + """
        KEY=\(sq(key.publicLine))
        mkdir -p "$H/.ssh"
        chmod 700 "$H/.ssh"
        touch "$AK"
        chmod 600 "$AK"
        if grep -qF -- "$BLOB" "$AK"; then
          echo "Key sudah ada di $AK, tidak ditambahkan lagi."
        else
          if [ -s "$AK" ] && [ -n "$(tail -c 1 "$AK")" ]; then echo >> "$AK"; fi
          printf '%s\\n' "$KEY" >> "$AK"
          echo "Key ditambahkan ke $AK"
        fi
        if [ -n "$U" ] && [ "$(id -u)" = 0 ]; then chown "$U:$(id -g "$U")" "$H/.ssh" "$AK"; fi

        """
    }

    public static func remove(_ key: SSHKey, user: String) -> String {
        header(key, user: user, title: "Cabut public key dari authorized_keys") + """
        if [ ! -f "$AK" ] || ! grep -qF -- "$BLOB" "$AK"; then
          echo "Key tidak ditemukan di $AK, tidak ada yang diubah."
          exit 0
        fi
        BAK="$AK.bak.$(date +%Y%m%d%H%M%S)"
        cp -p "$AK" "$BAK"
        grep -vF -- "$BLOB" "$AK" > "$AK.tmp" || true
        cat "$AK.tmp" > "$AK"
        rm -f "$AK.tmp"
        echo "Key dicabut dari $AK (backup: $BAK)"

        """
    }
}
